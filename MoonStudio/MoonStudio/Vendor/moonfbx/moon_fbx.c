#include "moon_fbx.h"
#include "../ufbx/ufbx.h"

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <math.h>

#define MF_MAX_FRAMES 4000

static char *mf_strdup(ufbx_string s) {
    char *out = (char *)malloc(s.length + 1);
    if (!out) return NULL;
    memcpy(out, s.data, s.length);
    out[s.length] = 0;
    return out;
}

static void mf_matrix_to_cols(const ufbx_matrix *m, float out[16]) {
    // ufbx_matrix 是 3x4 列主序：cols[0..3]
    for (int c = 0; c < 4; c++) {
        out[c * 4 + 0] = (float)m->cols[c].x;
        out[c * 4 + 1] = (float)m->cols[c].y;
        out[c * 4 + 2] = (float)m->cols[c].z;
        out[c * 4 + 3] = c == 3 ? 1.0f : 0.0f;
    }
}

static void mf_set_transform(const ufbx_transform *t, float tr[3], float rot[4], float sc[3]) {
    tr[0] = (float)t->translation.x; tr[1] = (float)t->translation.y; tr[2] = (float)t->translation.z;
    rot[0] = (float)t->rotation.x; rot[1] = (float)t->rotation.y; rot[2] = (float)t->rotation.z; rot[3] = (float)t->rotation.w;
    sc[0] = (float)t->scale.x; sc[1] = (float)t->scale.y; sc[2] = (float)t->scale.z;
}

static void mf_fill_texture(mf_texture *out, const ufbx_texture *tex) {
    memset(out, 0, sizeof(*out));
    if (!tex) return;
    if (tex->type != UFBX_TEXTURE_FILE && tex->file_textures.count > 0) tex = tex->file_textures.data[0];
    ufbx_string path = tex->filename.length ? tex->filename
                     : tex->relative_filename.length ? tex->relative_filename : tex->absolute_filename;
    out->path = path.length ? mf_strdup(path) : NULL;
    if (tex->content.size > 0) {
        out->data = tex->content.data;
        out->size = tex->content.size;
    }
}

static const ufbx_texture *mf_map_texture(const ufbx_material_map *a, const ufbx_material_map *b) {
    if (a && a->texture && a->texture_enabled) return a->texture;
    if (b && b->texture && b->texture_enabled) return b->texture;
    if (a && a->texture) return a->texture;
    if (b && b->texture) return b->texture;
    return NULL;
}

static void mf_fill_material(mf_material *out, const ufbx_material *m) {
    memset(out, 0, sizeof(*out));
    out->name = mf_strdup(m->name);
    out->base_color[0] = out->base_color[1] = out->base_color[2] = out->base_color[3] = 1.0f;
    const ufbx_material_map *bc = &m->pbr.base_color;
    if (bc->has_value) {
        out->base_color[0] = (float)bc->value_vec4.x;
        out->base_color[1] = (float)bc->value_vec4.y;
        out->base_color[2] = (float)bc->value_vec4.z;
        out->base_color[3] = bc->value_components >= 4 ? (float)bc->value_vec4.w : 1.0f;
    } else if (m->fbx.diffuse_color.has_value) {
        out->base_color[0] = (float)m->fbx.diffuse_color.value_vec3.x;
        out->base_color[1] = (float)m->fbx.diffuse_color.value_vec3.y;
        out->base_color[2] = (float)m->fbx.diffuse_color.value_vec3.z;
    }
    if (m->pbr.base_factor.has_value && m->pbr.base_factor.value_real > 0) {
        float f = (float)m->pbr.base_factor.value_real;
        for (int i = 0; i < 3; i++) out->base_color[i] *= f;
    }
    if (m->pbr.opacity.has_value) out->base_color[3] = (float)m->pbr.opacity.value_real;
    if (out->base_color[3] <= 0.001f) out->base_color[3] = 1.0f; // 很多导出器把透明度写成 0
    out->metallic = m->pbr.metalness.has_value ? (float)m->pbr.metalness.value_real : 0.0f;
    out->roughness = m->pbr.roughness.has_value ? (float)m->pbr.roughness.value_real : 0.6f;
    if (m->pbr.emission_color.has_value) {
        float f = m->pbr.emission_factor.has_value ? (float)m->pbr.emission_factor.value_real : 1.0f;
        out->emission[0] = (float)m->pbr.emission_color.value_vec3.x * f;
        out->emission[1] = (float)m->pbr.emission_color.value_vec3.y * f;
        out->emission[2] = (float)m->pbr.emission_color.value_vec3.z * f;
    }
    mf_fill_texture(&out->base_color_texture, mf_map_texture(&m->pbr.base_color, &m->fbx.diffuse_color));
    mf_fill_texture(&out->normal_texture, mf_map_texture(&m->pbr.normal_map, &m->fbx.normal_map));
    mf_fill_texture(&out->roughness_texture, mf_map_texture(&m->pbr.roughness, NULL));
    mf_fill_texture(&out->metallic_texture, mf_map_texture(&m->pbr.metalness, NULL));
    mf_fill_texture(&out->emission_texture, mf_map_texture(&m->pbr.emission_color, &m->fbx.emission_color));
}

// 交错顶点，便于 ufbx_generate_indices 去重
typedef struct mf_vertex {
    float pos[3];
    float nrm[3];
    float uv[2];
    uint16_t joints[4];
    float weights[4];
} mf_vertex;

static void mf_skin_weights(const ufbx_skin_deformer *skin, uint32_t vertex, mf_vertex *v) {
    memset(v->joints, 0, sizeof(v->joints));
    memset(v->weights, 0, sizeof(v->weights));
    if (!skin || vertex >= skin->vertices.count) { v->weights[0] = 1.0f; return; }
    ufbx_skin_vertex sv = skin->vertices.data[vertex];
    // 选权重最大的 4 个
    for (uint32_t i = 0; i < sv.num_weights; i++) {
        ufbx_skin_weight w = skin->weights.data[sv.weight_begin + i];
        float wf = (float)w.weight;
        int slot = -1;
        for (int k = 0; k < 4; k++) {
            if (wf > v->weights[k]) { slot = k; break; }
        }
        if (slot < 0) continue;
        for (int k = 3; k > slot; k--) { v->weights[k] = v->weights[k - 1]; v->joints[k] = v->joints[k - 1]; }
        v->weights[slot] = wf;
        v->joints[slot] = (uint16_t)w.cluster_index;
    }
    float total = v->weights[0] + v->weights[1] + v->weights[2] + v->weights[3];
    if (total > 1e-6f) {
        for (int k = 0; k < 4; k++) v->weights[k] /= total;
    } else {
        v->weights[0] = 1.0f;
    }
}

static bool mf_build_mesh(mf_scene *out, const ufbx_scene *scene, const ufbx_node *node, mf_mesh *mm, int default_material) {
    const ufbx_mesh *mesh = node->mesh;
    memset(mm, 0, sizeof(*mm));
    mm->name = mf_strdup(node->name);
    const ufbx_skin_deformer *skin = mesh->skin_deformers.count > 0 ? mesh->skin_deformers.data[0] : NULL;
    if (skin && skin->clusters.count == 0) skin = NULL;
    if (skin && skin->clusters.count > 65535) skin = NULL;
    mm->skinned = skin != NULL;
    mm->node = mm->skinned ? -1 : (int)node->typed_id;

    size_t tri_count = 0;
    for (size_t i = 0; i < mesh->material_parts.count; i++) tri_count += mesh->material_parts.data[i].num_triangles;
    if (mesh->material_parts.count == 0) tri_count = mesh->num_triangles;
    if (tri_count == 0) return false;

    size_t corner_count = tri_count * 3;
    mf_vertex *verts = (mf_vertex *)calloc(corner_count, sizeof(mf_vertex));
    uint32_t *indices = (uint32_t *)malloc(corner_count * sizeof(uint32_t));
    uint32_t *tri = (uint32_t *)malloc(mesh->max_face_triangles * 3 * sizeof(uint32_t));
    size_t part_total = mesh->material_parts.count ? mesh->material_parts.count : 1;
    mm->parts = (mf_part *)calloc(part_total, sizeof(mf_part));
    size_t *part_start = (size_t *)calloc(part_total, sizeof(size_t));
    if (!verts || !indices || !tri || !mm->parts || !part_start) { free(verts); free(indices); free(tri); free(part_start); return false; }

    // 静态网格：顶点从几何空间变到节点空间；蒙皮网格保持几何空间（逆绑定矩阵为 geometry_to_bone）
    ufbx_matrix to_node = mm->skinned ? (ufbx_matrix){ .m00 = 1, .m11 = 1, .m22 = 1 } : node->geometry_to_node;
    ufbx_matrix normal_m = ufbx_matrix_for_normals(&to_node);

    size_t corner = 0;
    for (size_t p = 0; p < part_total; p++) {
        part_start[p] = corner;
        const ufbx_mesh_part *part = mesh->material_parts.count ? &mesh->material_parts.data[p] : NULL;
        size_t face_count = part ? part->face_indices.count : mesh->faces.count;
        for (size_t f = 0; f < face_count; f++) {
            ufbx_face face = mesh->faces.data[part ? part->face_indices.data[f] : f];
            uint32_t n = ufbx_triangulate_face(tri, mesh->max_face_triangles * 3, mesh, face);
            for (uint32_t k = 0; k < n * 3; k++) {
                uint32_t ix = tri[k];
                mf_vertex *v = &verts[corner];
                ufbx_vec3 pos = ufbx_transform_position(&to_node, ufbx_get_vertex_vec3(&mesh->vertex_position, ix));
                v->pos[0] = (float)pos.x; v->pos[1] = (float)pos.y; v->pos[2] = (float)pos.z;
                if (mesh->vertex_normal.exists) {
                    ufbx_vec3 nr = ufbx_transform_direction(&normal_m, ufbx_get_vertex_vec3(&mesh->vertex_normal, ix));
                    double len = sqrt(nr.x * nr.x + nr.y * nr.y + nr.z * nr.z);
                    if (len > 1e-12) { nr.x /= len; nr.y /= len; nr.z /= len; }
                    v->nrm[0] = (float)nr.x; v->nrm[1] = (float)nr.y; v->nrm[2] = (float)nr.z;
                }
                if (mesh->vertex_uv.exists) {
                    ufbx_vec2 uv = ufbx_get_vertex_vec2(&mesh->vertex_uv, ix);
                    v->uv[0] = (float)uv.x; v->uv[1] = 1.0f - (float)uv.y; // FBX 的 V 轴向上
                }
                if (skin) mf_skin_weights(skin, mesh->vertex_indices.data[ix], v);
                corner++;
                if (corner > corner_count) break;
            }
        }
    }
    corner_count = corner;

    ufbx_vertex_stream stream = { verts, corner_count, sizeof(mf_vertex) };
    ufbx_error err;
    size_t vertex_count = ufbx_generate_indices(&stream, 1, indices, corner_count, NULL, &err);
    if (err.type != UFBX_ERROR_NONE) vertex_count = 0;
    if (vertex_count == 0) {
        free(verts); free(indices); free(tri); free(part_start);
        return false;
    }

    mm->vertex_count = vertex_count;
    mm->positions = (float *)malloc(vertex_count * 3 * sizeof(float));
    mm->normals = (float *)malloc(vertex_count * 3 * sizeof(float));
    mm->uvs = mesh->vertex_uv.exists ? (float *)malloc(vertex_count * 2 * sizeof(float)) : NULL;
    for (size_t i = 0; i < vertex_count; i++) {
        memcpy(&mm->positions[i * 3], verts[i].pos, 3 * sizeof(float));
        memcpy(&mm->normals[i * 3], verts[i].nrm, 3 * sizeof(float));
        if (mm->uvs) memcpy(&mm->uvs[i * 2], verts[i].uv, 2 * sizeof(float));
    }
    if (skin) {
        mm->joints = (uint16_t *)malloc(vertex_count * 4 * sizeof(uint16_t));
        mm->weights = (float *)malloc(vertex_count * 4 * sizeof(float));
        for (size_t i = 0; i < vertex_count; i++) {
            memcpy(&mm->joints[i * 4], verts[i].joints, 4 * sizeof(uint16_t));
            memcpy(&mm->weights[i * 4], verts[i].weights, 4 * sizeof(float));
        }
        mm->bone_count = skin->clusters.count;
        mm->bone_nodes = (int *)malloc(mm->bone_count * sizeof(int));
        mm->inverse_bind = (float *)malloc(mm->bone_count * 16 * sizeof(float));
        for (size_t c = 0; c < mm->bone_count; c++) {
            const ufbx_skin_cluster *cl = skin->clusters.data[c];
            mm->bone_nodes[c] = cl->bone_node ? (int)cl->bone_node->typed_id : 0;
            if (cl->bone_node) out->nodes[cl->bone_node->typed_id].is_bone = true;
            mf_matrix_to_cols(&cl->geometry_to_bone, &mm->inverse_bind[c * 16]);
        }
    }

    mm->part_count = part_total;
    for (size_t p = 0; p < part_total; p++) {
        size_t begin = part_start[p];
        size_t end = p + 1 < part_total ? part_start[p + 1] : corner_count;
        mf_part *mp = &mm->parts[p];
        mp->index_count = end - begin;
        mp->indices = (uint32_t *)malloc((mp->index_count ? mp->index_count : 1) * sizeof(uint32_t));
        memcpy(mp->indices, indices + begin, mp->index_count * sizeof(uint32_t));
        const ufbx_material *mat = NULL;
        if (mesh->material_parts.count) {
            uint32_t mi = mesh->material_parts.data[p].index;
            if (mi < node->materials.count) mat = node->materials.data[mi];
            else if (mi < mesh->materials.count) mat = mesh->materials.data[mi];
        }
        mp->material = mat ? (int)mat->typed_id : default_material;
    }
    free(verts); free(indices); free(tri); free(part_start);
    (void)scene;
    return true;
}

static int mf_transform_equal(const ufbx_transform *a, const ufbx_transform *b) {
    const double e = 1e-5;
    return fabs(a->translation.x - b->translation.x) < e && fabs(a->translation.y - b->translation.y) < e
        && fabs(a->translation.z - b->translation.z) < e && fabs(a->rotation.x - b->rotation.x) < e
        && fabs(a->rotation.y - b->rotation.y) < e && fabs(a->rotation.z - b->rotation.z) < e
        && fabs(a->rotation.w - b->rotation.w) < e && fabs(a->scale.x - b->scale.x) < e
        && fabs(a->scale.y - b->scale.y) < e && fabs(a->scale.z - b->scale.z) < e;
}

static void mf_build_anim(const ufbx_scene *scene, const ufbx_anim_stack *stack, mf_anim *ma) {
    memset(ma, 0, sizeof(*ma));
    ma->name = mf_strdup(stack->name);
    ma->fps = 30.0;
    double duration = stack->time_end - stack->time_begin;
    if (!(duration > 0)) duration = 0;
    ma->duration = duration;
    size_t frames = (size_t)ceil(duration * ma->fps) + 1;
    if (frames < 2) frames = 2;
    if (frames > MF_MAX_FRAMES) frames = MF_MAX_FRAMES;
    ma->frame_count = frames;

    size_t node_count = scene->nodes.count;
    ufbx_transform *samples = (ufbx_transform *)malloc(frames * sizeof(ufbx_transform));
    int *tracks = (int *)malloc(node_count * sizeof(int));
    float *t = (float *)malloc(node_count * frames * 3 * sizeof(float));
    float *r = (float *)malloc(node_count * frames * 4 * sizeof(float));
    float *s = (float *)malloc(node_count * frames * 3 * sizeof(float));
    if (!samples || !tracks || !t || !r || !s) { free(samples); free(tracks); free(t); free(r); free(s); return; }

    size_t track_count = 0;
    for (size_t n = 0; n < node_count; n++) {
        const ufbx_node *node = scene->nodes.data[n];
        if (node->is_root) continue;
        bool varies = false;
        for (size_t f = 0; f < frames; f++) {
            double time = stack->time_begin + (frames > 1 ? duration * (double)f / (double)(frames - 1) : 0);
            samples[f] = ufbx_evaluate_transform(stack->anim, node, time);
            if (f > 0 && !mf_transform_equal(&samples[f], &samples[0])) varies = true;
        }
        if (!varies && mf_transform_equal(&samples[0], &node->local_transform)) continue;
        tracks[track_count] = (int)n;
        for (size_t f = 0; f < frames; f++) {
            size_t i = track_count * frames + f;
            mf_set_transform(&samples[f], &t[i * 3], &r[i * 4], &s[i * 3]);
        }
        track_count++;
    }
    free(samples);
    ma->track_count = track_count;
    ma->track_nodes = tracks;
    ma->translations = t;
    ma->rotations = r;
    ma->scales = s;
}

mf_scene *mf_load(const char *path, char *error, size_t error_size) {
    ufbx_load_opts opts;
    memset(&opts, 0, sizeof(opts));
    opts.target_axes = ufbx_axes_right_handed_y_up;
    opts.target_unit_meters = 1.0;
    opts.space_conversion = UFBX_SPACE_CONVERSION_TRANSFORM_ROOT;
    opts.generate_missing_normals = true;
    opts.load_external_files = true;
    opts.ignore_missing_external_files = true;
    opts.clean_skin_weights = true;

    ufbx_error err;
    ufbx_scene *scene = ufbx_load_file(path, &opts, &err);
    if (!scene) {
        if (error && error_size) {
            char buf[1024];
            ufbx_format_error(buf, sizeof(buf), &err);
            snprintf(error, error_size, "%s", buf);
        }
        return NULL;
    }

    mf_scene *out = (mf_scene *)calloc(1, sizeof(mf_scene));
    out->internal = scene;

    out->node_count = scene->nodes.count;
    out->nodes = (mf_node *)calloc(out->node_count ? out->node_count : 1, sizeof(mf_node));
    for (size_t i = 0; i < scene->nodes.count; i++) {
        const ufbx_node *n = scene->nodes.data[i];
        mf_node *mn = &out->nodes[i];
        mn->name = mf_strdup(n->name);
        mn->parent = n->parent ? (int)n->parent->typed_id : -1;
        mf_set_transform(&n->local_transform, mn->translation, mn->rotation, mn->scale);
        mn->is_bone = n->bone != NULL;
    }

    // 材质：场景材质 + 一个默认材质
    out->material_count = scene->materials.count + 1;
    out->materials = (mf_material *)calloc(out->material_count, sizeof(mf_material));
    for (size_t i = 0; i < scene->materials.count; i++) mf_fill_material(&out->materials[i], scene->materials.data[i]);
    int default_material = (int)scene->materials.count;
    mf_material *dm = &out->materials[default_material];
    dm->name = mf_strdup((ufbx_string){ "Default", 7 });
    dm->base_color[0] = dm->base_color[1] = dm->base_color[2] = 0.8f; dm->base_color[3] = 1;
    dm->roughness = 0.6f;

    size_t mesh_nodes = 0;
    for (size_t i = 0; i < scene->nodes.count; i++) if (scene->nodes.data[i]->mesh) mesh_nodes++;
    out->meshes = (mf_mesh *)calloc(mesh_nodes ? mesh_nodes : 1, sizeof(mf_mesh));
    for (size_t i = 0; i < scene->nodes.count; i++) {
        const ufbx_node *n = scene->nodes.data[i];
        if (!n->mesh) continue;
        if (mf_build_mesh(out, scene, n, &out->meshes[out->mesh_count], default_material)) out->mesh_count++;
    }

    out->anims = (mf_anim *)calloc(scene->anim_stacks.count ? scene->anim_stacks.count : 1, sizeof(mf_anim));
    for (size_t i = 0; i < scene->anim_stacks.count; i++) {
        mf_build_anim(scene, scene->anim_stacks.data[i], &out->anims[out->anim_count]);
        if (out->anims[out->anim_count].track_count > 0) out->anim_count++;
        else {
            free(out->anims[out->anim_count].name);
            free(out->anims[out->anim_count].track_nodes);
            free(out->anims[out->anim_count].translations);
            free(out->anims[out->anim_count].rotations);
            free(out->anims[out->anim_count].scales);
        }
    }
    return out;
}

static void mf_free_texture(mf_texture *t) { free(t->path); }

void mf_free(mf_scene *s) {
    if (!s) return;
    for (size_t i = 0; i < s->node_count; i++) free(s->nodes[i].name);
    free(s->nodes);
    for (size_t i = 0; i < s->mesh_count; i++) {
        mf_mesh *m = &s->meshes[i];
        free(m->name); free(m->positions); free(m->normals); free(m->uvs); free(m->joints); free(m->weights);
        free(m->bone_nodes); free(m->inverse_bind);
        for (size_t p = 0; p < m->part_count; p++) free(m->parts[p].indices);
        free(m->parts);
    }
    free(s->meshes);
    for (size_t i = 0; i < s->material_count; i++) {
        mf_material *m = &s->materials[i];
        free(m->name);
        mf_free_texture(&m->base_color_texture); mf_free_texture(&m->normal_texture);
        mf_free_texture(&m->roughness_texture); mf_free_texture(&m->metallic_texture);
        mf_free_texture(&m->emission_texture);
    }
    free(s->materials);
    for (size_t i = 0; i < s->anim_count; i++) {
        mf_anim *a = &s->anims[i];
        free(a->name); free(a->track_nodes); free(a->translations); free(a->rotations); free(a->scales);
    }
    free(s->anims);
    ufbx_free_scene((ufbx_scene *)s->internal);
    free(s);
}
