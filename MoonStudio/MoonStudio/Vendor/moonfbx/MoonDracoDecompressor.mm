// GLTFKit2 的 Draco 解码插件（KHR_draco_mesh_compression），基于 GLTFKit2 示例 SampleDracoPlugin（MIT）。
// Draco 库来自 DracoSwift（warrenm/DracoSwift，Apache-2.0）。
#import "MoonFBXImporter.h"
#import <GLTFKit2/GLTFKit2.h>
#include <stdlib.h>
#include <string.h>

#if __has_include(<draco/compression/decode.h>)
#include <draco/compression/decode.h>
#define MOON_HAS_DRACO 1
#elif __has_include("draco/compression/decode.h")
#include "draco/compression/decode.h"
#define MOON_HAS_DRACO 1
#else
#define MOON_HAS_DRACO 0
#endif

#if MOON_HAS_DRACO

static GLTFComponentType MoonComponentType(draco::DataType type) {
    switch (type) {
        case draco::DT_INT8: return GLTFComponentTypeByte;
        case draco::DT_UINT8: return GLTFComponentTypeUnsignedByte;
        case draco::DT_INT16: return GLTFComponentTypeShort;
        case draco::DT_UINT16: return GLTFComponentTypeUnsignedShort;
        case draco::DT_UINT32: return GLTFComponentTypeUnsignedInt;
        case draco::DT_FLOAT32: return GLTFComponentTypeFloat;
        default: return GLTFComponentTypeInvalid;
    }
}

static NSData *MoonCopyAttribute(const draco::PointCloud &pc, const draco::PointAttribute &pa) {
    int pointCount = pc.num_points();
    int elementSize = pa.num_components() * draco::DataTypeLength(pa.data_type());
    size_t dataSize = (size_t)pointCount * (size_t)elementSize;
    char *data = (char *)malloc(dataSize > 0 ? dataSize : 1);
    if (pa.is_mapping_identity()) {
        memcpy(data, pa.GetAddress(draco::AttributeValueIndex(0)), dataSize);
    } else {
        for (draco::PointIndex i(0); i < pointCount; ++i) {
            pa.GetValue(pa.mapped_index(i), data + i.value() * elementSize);
        }
    }
    return [NSData dataWithBytesNoCopy:data length:dataSize freeWhenDone:YES];
}

@interface MoonDracoDecompressor : NSObject <GLTFDracoMeshDecompressor>
@end

@implementation MoonDracoDecompressor

+ (GLTFPrimitive *)newPrimitiveForCompressedBufferView:(GLTFBufferView *)bufferView
                                          attributeMap:(NSDictionary<NSString *, NSNumber *> *)attributeMap {
    NSData *backing = bufferView.buffer.data;
    if (!backing || bufferView.offset + bufferView.length > (NSInteger)backing.length) {
        return [[GLTFPrimitive alloc] initWithPrimitiveType:GLTFPrimitiveTypeTriangles attributes:@[] indices:nil];
    }
    draco::DecoderBuffer buffer;
    buffer.Init((const char *)backing.bytes + bufferView.offset, bufferView.length);
    draco::Decoder decoder;
    NSMutableArray<GLTFAttribute *> *attributes = [NSMutableArray array];
    GLTFAccessor *indexAccessor = nil;

    auto typeOrStatus = draco::Decoder::GetEncodedGeometryType(&buffer);
    if (typeOrStatus.ok() && typeOrStatus.value() == draco::TRIANGULAR_MESH) {
        auto meshOrStatus = decoder.DecodeMeshFromBuffer(&buffer);
        if (meshOrStatus.ok()) {
            std::unique_ptr<draco::Mesh> mesh = std::move(meshOrStatus).value();
            draco::Mesh *meshPtr = mesh.get();
            for (NSString *name in attributeMap) {
                const draco::PointAttribute *attr = meshPtr->GetAttributeByUniqueId(attributeMap[name].unsignedIntValue);
                if (!attr) continue;
                NSData *data = MoonCopyAttribute(*meshPtr, *attr);
                GLTFBuffer *b = [[GLTFBuffer alloc] initWithData:data];
                GLTFBufferView *view = [[GLTFBufferView alloc] initWithBuffer:b length:(NSInteger)data.length offset:0 stride:0];
                GLTFAccessor *accessor = [[GLTFAccessor alloc] initWithBufferView:view
                                                                           offset:0
                                                                    componentType:MoonComponentType(attr->data_type())
                                                                        dimension:(GLTFValueDimension)attr->num_components()
                                                                            count:meshPtr->num_points()
                                                                       normalized:attr->normalized()];
                [attributes addObject:[[GLTFAttribute alloc] initWithName:name accessor:accessor]];
            }
            size_t indexCount = (size_t)meshPtr->num_faces() * 3;
            uint32_t *indices = (uint32_t *)calloc(indexCount > 0 ? indexCount : 1, sizeof(uint32_t));
            for (uint32_t f = 0; f < meshPtr->num_faces(); ++f) {
                const auto &face = meshPtr->face(draco::FaceIndex(f));
                indices[f * 3 + 0] = face[0].value();
                indices[f * 3 + 1] = face[1].value();
                indices[f * 3 + 2] = face[2].value();
            }
            NSData *indexData = [NSData dataWithBytesNoCopy:indices length:indexCount * sizeof(uint32_t) freeWhenDone:YES];
            GLTFBuffer *ib = [[GLTFBuffer alloc] initWithData:indexData];
            GLTFBufferView *iv = [[GLTFBufferView alloc] initWithBuffer:ib length:(NSInteger)indexData.length offset:0 stride:0];
            indexAccessor = [[GLTFAccessor alloc] initWithBufferView:iv offset:0 componentType:GLTFComponentTypeUnsignedInt
                                                          dimension:GLTFValueDimensionScalar count:(NSInteger)indexCount normalized:NO];
        }
    }
    return [[GLTFPrimitive alloc] initWithPrimitiveType:GLTFPrimitiveTypeTriangles attributes:attributes indices:indexAccessor];
}

@end

BOOL MoonRegisterDracoDecompressor(void) {
    GLTFAsset.dracoDecompressorClassName = NSStringFromClass([MoonDracoDecompressor class]);
    return YES;
}

#else

BOOL MoonRegisterDracoDecompressor(void) {
    return NO;
}

#endif
