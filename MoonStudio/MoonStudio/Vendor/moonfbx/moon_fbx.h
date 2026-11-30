// moon_fbx: 把 ufbx 场景转换成扁平数组，供 SceneKit 构建使用。
// 纯 C，可在任何平台编译测试。
#ifndef MOON_FBX_H
#define MOON_FBX_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct mf_node {
    char *name;
    int parent;              // -1 = 场景根
    float translation[3];
    float rotation[4];       // 四元数 x y z w
    float scale[3];
    bool is_bone;
} mf_node;

typedef struct mf_part {
    int material;            // mf_scene.materials 下标
    uint32_t *indices;
    size_t index_count;
} mf_part;

typedef struct mf_mesh {
    char *name;
    int node;                // 静态网格挂在这个节点下；蒙皮网格挂在场景根（-1）
    bool skinned;
    size_t vertex_count;
    float *positions;        // 3 / 顶点
    float *normals;          // 3 / 顶点
    float *uvs;              // 2 / 顶点，可能为 NULL
    uint16_t *joints;        // 4 / 顶点（蒙皮）
    float *weights;          // 4 / 顶点（蒙皮）
    size_t bone_count;
    int *bone_nodes;         // 每根骨骼对应的 mf_node 下标
    float *inverse_bind;     // 16 / 骨骼，列主序
    mf_part *parts;
    size_t part_count;
} mf_mesh;

typedef struct mf_texture {
    char *path;              // 文件中记录的路径（可能是绝对路径）
    const void *data;        // 嵌入或已读取的内容
    size_t size;
} mf_texture;

typedef struct mf_material {
    char *name;
    float base_color[4];
    float metallic;
    float roughness;
    float emission[3];
    mf_texture base_color_texture;
    mf_texture normal_texture;
    mf_texture roughness_texture;
    mf_texture metallic_texture;
    mf_texture emission_texture;
} mf_material;

typedef struct mf_anim {
    char *name;
    double duration;
    double fps;
    size_t frame_count;
    size_t track_count;
    int *track_nodes;        // mf_node 下标
    float *translations;     // track * frame * 3
    float *rotations;        // track * frame * 4
    float *scales;           // track * frame * 3
} mf_anim;

typedef struct mf_scene {
    mf_node *nodes;
    size_t node_count;
    mf_mesh *meshes;
    size_t mesh_count;
    mf_material *materials;
    size_t material_count;
    mf_anim *anims;
    size_t anim_count;
    void *internal;          // ufbx_scene*（贴图内容依赖它的生命周期）
} mf_scene;

// 成功返回场景；失败返回 NULL，并把原因写进 error（可为 NULL）。
mf_scene *mf_load(const char *path, char *error, size_t error_size);
void mf_free(mf_scene *scene);

#ifdef __cplusplus
}
#endif

#endif
