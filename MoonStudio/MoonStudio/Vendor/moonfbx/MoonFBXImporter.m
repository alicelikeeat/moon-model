#import "MoonFBXImporter.h"
#import <UIKit/UIKit.h>
#include "moon_fbx.h"

static NSString *const MoonFBXErrorDomain = @"MoonFBXImporter";

static NSString *MFString(const char *s, NSString *fallback) {
    if (!s || !s[0]) return fallback;
    return [NSString stringWithUTF8String:s] ?: fallback;
}

static SCNMatrix4 MFMatrix(const float *c) {
    SCNMatrix4 m;
    m.m11 = c[0];  m.m12 = c[1];  m.m13 = c[2];  m.m14 = c[3];
    m.m21 = c[4];  m.m22 = c[5];  m.m23 = c[6];  m.m24 = c[7];
    m.m31 = c[8];  m.m32 = c[9];  m.m33 = c[10]; m.m34 = c[11];
    m.m41 = c[12]; m.m42 = c[13]; m.m43 = c[14]; m.m44 = c[15];
    return m;
}

@interface MoonFBXTextureResolver : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory;
- (nullable UIImage *)imageForTexture:(const mf_texture *)texture;
@end

@implementation MoonFBXTextureResolver {
    NSURL *_directory;
    NSMutableDictionary<NSString *, NSURL *> *_byName;   // 小写文件名 → URL
    NSMutableDictionary<NSString *, UIImage *> *_cache;
}

- (instancetype)initWithDirectory:(NSURL *)directory {
    if ((self = [super init])) {
        _directory = directory;
        _cache = [NSMutableDictionary dictionary];
        _byName = [NSMutableDictionary dictionary];
        // 先搜模型所在目录，再搜上一级（ZIP 里常见 model/xx.fbx + textures/ 并列）
        NSMutableArray<NSURL *> *roots = [NSMutableArray arrayWithObject:directory];
        NSURL *parent = directory.URLByDeletingLastPathComponent;
        if (![parent.lastPathComponent isEqualToString:@"Models"] && ![parent.path isEqualToString:directory.path]) {
            [roots addObject:parent];
        }
        for (NSURL *root in roots) {
            NSDirectoryEnumerator *e = [NSFileManager.defaultManager enumeratorAtURL:root
                                                          includingPropertiesForKeys:nil
                                                                             options:NSDirectoryEnumerationSkipsHiddenFiles
                                                                        errorHandler:nil];
            NSUInteger visited = 0;
            for (NSURL *url in e) {
                if (++visited > 5000) break;
                NSString *key = url.lastPathComponent.lowercaseString;
                if (!_byName[key]) _byName[key] = url;
            }
        }
    }
    return self;
}

- (nullable UIImage *)imageForTexture:(const mf_texture *)texture {
    if (texture->data && texture->size > 0) {
        NSString *key = [NSString stringWithFormat:@"blob:%p:%zu", texture->data, texture->size];
        UIImage *cached = _cache[key];
        if (cached) return cached;
        NSData *data = [NSData dataWithBytes:texture->data length:texture->size];
        UIImage *image = [UIImage imageWithData:data];
        if (image) { _cache[key] = image; return image; }
    }
    if (!texture->path) return nil;
    NSString *raw = MFString(texture->path, @"");
    if (raw.length == 0) return nil;
    UIImage *cached = _cache[raw];
    if (cached) return cached;

    // FBX 里常存 Windows 绝对路径，按以下顺序找：原路径 → 相对模型目录 → 同名文件
    NSString *normalized = [raw stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    NSMutableArray<NSURL *> *candidates = [NSMutableArray array];
    if ([normalized hasPrefix:@"/"]) [candidates addObject:[NSURL fileURLWithPath:normalized]];
    [candidates addObject:[_directory URLByAppendingPathComponent:normalized]];
    NSURL *byName = _byName[normalized.lastPathComponent.lowercaseString];
    if (byName) [candidates addObject:byName];

    for (NSURL *url in candidates) {
        if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) continue;
        UIImage *image = [UIImage imageWithContentsOfFile:url.path];
        if (image) { _cache[raw] = image; return image; }
    }
    return nil;
}

@end

@implementation MoonFBXImporter

+ (nullable SCNScene *)sceneWithURL:(NSURL *)url error:(NSError **)error {
    char message[1024] = {0};
    mf_scene *fbx = mf_load(url.fileSystemRepresentation, message, sizeof(message));
    if (!fbx) {
        if (error) {
            NSString *detail = MFString(message, @"未知错误");
            *error = [NSError errorWithDomain:MoonFBXErrorDomain code:1
                                     userInfo:@{NSLocalizedDescriptionKey: [@"FBX 解析失败：" stringByAppendingString:detail]}];
        }
        return nil;
    }

    SCNScene *scene = [SCNScene scene];
    SCNNode *container = [SCNNode node];
    container.name = url.URLByDeletingPathExtension.lastPathComponent;
    [scene.rootNode addChildNode:container];

    // 节点
    NSMutableArray<SCNNode *> *nodes = [NSMutableArray arrayWithCapacity:fbx->node_count];
    for (size_t i = 0; i < fbx->node_count; i++) {
        const mf_node *n = &fbx->nodes[i];
        SCNNode *node = [SCNNode node];
        node.name = MFString(n->name, i == 0 ? @"RootNode" : [NSString stringWithFormat:@"Node %zu", i]);
        node.position = SCNVector3Make(n->translation[0], n->translation[1], n->translation[2]);
        node.orientation = SCNVector4Make(n->rotation[0], n->rotation[1], n->rotation[2], n->rotation[3]);
        node.scale = SCNVector3Make(n->scale[0], n->scale[1], n->scale[2]);
        [nodes addObject:node];
    }
    for (size_t i = 0; i < fbx->node_count; i++) {
        int parent = fbx->nodes[i].parent;
        if (parent >= 0 && (size_t)parent < fbx->node_count && parent != (int)i) {
            [nodes[parent] addChildNode:nodes[i]];
        } else {
            [container addChildNode:nodes[i]];
        }
    }

    // 材质
    MoonFBXTextureResolver *resolver = [[MoonFBXTextureResolver alloc] initWithDirectory:url.URLByDeletingLastPathComponent];
    NSMutableArray<SCNMaterial *> *materials = [NSMutableArray arrayWithCapacity:fbx->material_count];
    for (size_t i = 0; i < fbx->material_count; i++) {
        const mf_material *m = &fbx->materials[i];
        SCNMaterial *mat = [SCNMaterial material];
        mat.name = MFString(m->name, [NSString stringWithFormat:@"Material %zu", i]);
        mat.lightingModelName = SCNLightingModelPhysicallyBased;
        UIColor *base = [UIColor colorWithRed:m->base_color[0] green:m->base_color[1] blue:m->base_color[2] alpha:1];
        UIImage *baseImage = [resolver imageForTexture:&m->base_color_texture];
        if (baseImage) {
            mat.diffuse.contents = baseImage;
            BOOL tinted = m->base_color[0] < 0.99f || m->base_color[1] < 0.99f || m->base_color[2] < 0.99f;
            if (tinted && (m->base_color[0] + m->base_color[1] + m->base_color[2]) > 0.05f) mat.multiply.contents = base;
        } else {
            mat.diffuse.contents = base;
        }
        UIImage *normal = [resolver imageForTexture:&m->normal_texture];
        if (normal) mat.normal.contents = normal;
        UIImage *rough = [resolver imageForTexture:&m->roughness_texture];
        mat.roughness.contents = rough ?: @(m->roughness);
        UIImage *metal = [resolver imageForTexture:&m->metallic_texture];
        mat.metalness.contents = metal ?: @(m->metallic);
        UIImage *emission = [resolver imageForTexture:&m->emission_texture];
        if (emission) {
            mat.emission.contents = emission;
        } else if (m->emission[0] + m->emission[1] + m->emission[2] > 0.001f) {
            mat.emission.contents = [UIColor colorWithRed:m->emission[0] green:m->emission[1] blue:m->emission[2] alpha:1];
        }
        if (m->base_color[3] < 0.999f) {
            mat.transparency = m->base_color[3];
            mat.blendMode = SCNBlendModeAlpha;
        }
        [materials addObject:mat];
    }

    // 网格
    for (size_t i = 0; i < fbx->mesh_count; i++) {
        const mf_mesh *mm = &fbx->meshes[i];
        NSInteger count = (NSInteger)mm->vertex_count;
        NSMutableArray<SCNGeometrySource *> *sources = [NSMutableArray array];
        NSData *pos = [NSData dataWithBytes:mm->positions length:count * 3 * sizeof(float)];
        [sources addObject:[SCNGeometrySource geometrySourceWithData:pos semantic:SCNGeometrySourceSemanticVertex vectorCount:count
                                                     floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12]];
        NSData *nrm = [NSData dataWithBytes:mm->normals length:count * 3 * sizeof(float)];
        [sources addObject:[SCNGeometrySource geometrySourceWithData:nrm semantic:SCNGeometrySourceSemanticNormal vectorCount:count
                                                     floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12]];
        if (mm->uvs) {
            NSData *uv = [NSData dataWithBytes:mm->uvs length:count * 2 * sizeof(float)];
            [sources addObject:[SCNGeometrySource geometrySourceWithData:uv semantic:SCNGeometrySourceSemanticTexcoord vectorCount:count
                                                         floatComponents:YES componentsPerVector:2 bytesPerComponent:4 dataOffset:0 dataStride:8]];
        }
        NSMutableArray<SCNGeometryElement *> *elements = [NSMutableArray array];
        NSMutableArray<SCNMaterial *> *partMaterials = [NSMutableArray array];
        for (size_t p = 0; p < mm->part_count; p++) {
            const mf_part *part = &mm->parts[p];
            if (part->index_count < 3) continue;
            NSData *idx = [NSData dataWithBytes:part->indices length:part->index_count * sizeof(uint32_t)];
            [elements addObject:[SCNGeometryElement geometryElementWithData:idx primitiveType:SCNGeometryPrimitiveTypeTriangles
                                                             primitiveCount:(NSInteger)(part->index_count / 3) bytesPerIndex:4]];
            int mi = part->material;
            [partMaterials addObject:(mi >= 0 && (size_t)mi < materials.count) ? materials[mi] : materials.lastObject];
        }
        if (elements.count == 0) continue;
        SCNGeometry *geometry = [SCNGeometry geometryWithSources:sources elements:elements];
        geometry.name = MFString(mm->name, @"Mesh");
        geometry.materials = partMaterials;

        if (mm->skinned) {
            SCNNode *meshNode = [SCNNode nodeWithGeometry:geometry];
            meshNode.name = geometry.name;
            [container addChildNode:meshNode];

            NSMutableArray<SCNNode *> *bones = [NSMutableArray arrayWithCapacity:mm->bone_count];
            NSMutableArray<NSValue *> *ibms = [NSMutableArray arrayWithCapacity:mm->bone_count];
            for (size_t b = 0; b < mm->bone_count; b++) {
                int ni = mm->bone_nodes[b];
                [bones addObject:(ni >= 0 && (size_t)ni < nodes.count) ? nodes[ni] : container];
                [ibms addObject:[NSValue valueWithSCNMatrix4:MFMatrix(&mm->inverse_bind[b * 16])]];
            }
            NSData *w = [NSData dataWithBytes:mm->weights length:count * 4 * sizeof(float)];
            NSData *j = [NSData dataWithBytes:mm->joints length:count * 4 * sizeof(uint16_t)];
            SCNGeometrySource *weights = [SCNGeometrySource geometrySourceWithData:w semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:count
                                                                   floatComponents:YES componentsPerVector:4 bytesPerComponent:4 dataOffset:0 dataStride:16];
            SCNGeometrySource *joints = [SCNGeometrySource geometrySourceWithData:j semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:count
                                                                  floatComponents:NO componentsPerVector:4 bytesPerComponent:2 dataOffset:0 dataStride:8];
            SCNSkinner *skinner = [SCNSkinner skinnerWithBaseGeometry:geometry bones:bones
                                            boneInverseBindTransforms:ibms boneWeights:weights boneIndices:joints];
            skinner.skeleton = container;
            meshNode.skinner = skinner;
        } else {
            int ni = mm->node;
            SCNNode *owner = (ni >= 0 && (size_t)ni < nodes.count) ? nodes[ni] : container;
            if (owner.geometry) {
                SCNNode *child = [SCNNode nodeWithGeometry:geometry];
                child.name = geometry.name;
                [owner addChildNode:child];
            } else {
                owner.geometry = geometry;
            }
        }
    }

    // 动画：每个 anim stack 一段，按节点生成位置 / 旋转 / 缩放关键帧
    for (size_t a = 0; a < fbx->anim_count; a++) {
        const mf_anim *anim = &fbx->anims[a];
        if (anim->frame_count < 2 || anim->duration <= 0) continue;
        NSString *key = MFString(anim->name, [NSString stringWithFormat:@"Take %zu", a + 1]);
        NSMutableArray<NSNumber *> *keyTimes = [NSMutableArray arrayWithCapacity:anim->frame_count];
        for (size_t f = 0; f < anim->frame_count; f++) [keyTimes addObject:@((double)f / (double)(anim->frame_count - 1))];

        for (size_t t = 0; t < anim->track_count; t++) {
            int ni = anim->track_nodes[t];
            if (ni < 0 || (size_t)ni >= nodes.count) continue;
            NSMutableArray *positions = [NSMutableArray arrayWithCapacity:anim->frame_count];
            NSMutableArray *rotations = [NSMutableArray arrayWithCapacity:anim->frame_count];
            NSMutableArray *scales = [NSMutableArray arrayWithCapacity:anim->frame_count];
            for (size_t f = 0; f < anim->frame_count; f++) {
                size_t i = t * anim->frame_count + f;
                const float *tr = &anim->translations[i * 3];
                const float *ro = &anim->rotations[i * 4];
                const float *sc = &anim->scales[i * 3];
                [positions addObject:[NSValue valueWithSCNVector3:SCNVector3Make(tr[0], tr[1], tr[2])]];
                [rotations addObject:[NSValue valueWithSCNVector4:SCNVector4Make(ro[0], ro[1], ro[2], ro[3])]];
                [scales addObject:[NSValue valueWithSCNVector3:SCNVector3Make(sc[0], sc[1], sc[2])]];
            }
            CAKeyframeAnimation *p = [CAKeyframeAnimation animationWithKeyPath:@"position"];
            p.values = positions; p.keyTimes = keyTimes;
            CAKeyframeAnimation *r = [CAKeyframeAnimation animationWithKeyPath:@"orientation"];
            r.values = rotations; r.keyTimes = keyTimes;
            CAKeyframeAnimation *s = [CAKeyframeAnimation animationWithKeyPath:@"scale"];
            s.values = scales; s.keyTimes = keyTimes;
            CAAnimationGroup *group = [CAAnimationGroup animation];
            group.animations = @[p, r, s];
            group.duration = anim->duration;
            group.repeatCount = HUGE_VALF;

            SCNAnimation *scnAnim = [SCNAnimation animationWithCAAnimation:group];
            scnAnim.usesSceneTimeBase = NO;
            scnAnim.repeatCount = HUGE_VALF;
            SCNAnimationPlayer *player = [SCNAnimationPlayer animationPlayerWithAnimation:scnAnim];
            [nodes[ni] addAnimationPlayer:player forKey:key];
            [player stop];
        }
    }

    mf_free(fbx);
    return scene;
}

@end
