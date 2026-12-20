// FM3Static (2026-12-12, STATIC-WORLD.md): what never moves, drawn from GPU-written draw lists inside Godot's opaque pass. The
// scene's opaque meshes go into one vertex and one index buffer, cut into chunks; a compute pass per view picks the
// visible chunks; one counted multi-draw per class (pipeline) draws them, every texture bound at once. Hooks: our Godot
// patch (render_forward_clustered.h FM3StaticHooks). Shaders: res://static/*.glsl. Render thread = main thread only.
#pragma once

#include "core/object/ref_counted.h"
#include "core/templates/hash_map.h"
#include "core/templates/local_vector.h"
#include "core/variant/dictionary.h"
#include "scene/resources/material.h"
#include "scene/resources/mesh.h"
#include "scene/resources/texture.h"
#include "servers/rendering/rendering_device.h"
#include "core/os/mutex.h"

class RenderDataRD;

class FM3Static : public RefCounted {
	GDCLASS(FM3Static, RefCounted);

	struct Chunk {
		float sphere[4];
		uint32_t first_index, index_count, material, cls;
		uint32_t node, layers, base, pad;
		float cone[4]; // (2026-12-16) its triangles' facing: axis, half-angle (radians); NO_CONE: never back-facing as a whole
	};
	static constexpr float NO_CONE = 10.0f;
	struct Mat {
		uint32_t tex[4], tex_b[4];
		float scale01[4], scale23[4], rot4[4], tint0[4], tint1[4], tint2[4], add0[4], add1[4], color[4], bias[4];
	};
	struct View { // std140, common.glsl ViewBlock
		float projection[16], view[16], cam[4], planes[6][4];
		uint32_t cull[4];
		float fog_color[4], fog_k[4], car_k[4], cars[16][4], ambient[4], sun[4], shadow_tint[4], road_spec[4], road_gloss[4], sun_dir[4];
		float env_zenith[4], env_horizon[4], env_ground[4], bias[4], misc[4], misc2[4], shadow_px[4], kernel[32][4], viewport[4];
		float hiz[4];
	};
	struct Class { // one pipeline
		int mode = 0;
		bool two_sided = false;
		bool car_shadow = false;
		int cut = 0; // 0 solid, 1 cut out below alpha_cut, 2 the same with alpha to coverage (fm3_baked_cut),
				// 3 blended, in the order added (decals, grass: after everything else, no depth written),
				// 4 the sky dome: kept on each view's camera, drawn after the solid and cut-out world, only where nothing stands
		uint32_t first_chunk = 0;
		uint32_t chunk_count = 0;
	};
	struct Slot { // one view's buffers, reused every frame in the order the views are drawn
		RID view_ub, commands, counts, cull_set, depth_set, draw_set, shadow_tex, light_buf;
		RID merged, totals, compact_set; // (FM3_STATIC_MERGE: each class's bins in one list, compact.glsl)
		RID people_cmd, people_vis, people_cull_set, people_draw_set;
		// (one a view: kept by its render buffers)
		ObjectID owner;
		RID hiz0, hiz1, hiz_set0, hiz_set1, occ_depth, occ_fb, occ_cmd, occ_counts, occ_cull_set, occ_draw_set;
		Size2i hiz_size;
	};
	struct Item {
		Ref<Mesh> mesh;
		Transform3D xform;
		uint32_t material = 0;
		uint32_t layers = 1;
		uint32_t node = 0;
		int cls = 0;
	};

	LocalVector<Item> items;
	LocalVector<Class> classes;
	LocalVector<Chunk> chunks;
	LocalVector<Mat> mats;
	LocalVector<Ref<ShaderMaterial>> mat_src;
	LocalVector<Ref<Texture2D>> textures;
	HashMap<RID, uint32_t> tex_index;
	LocalVector<uint32_t> hidden;
	View globals = {};
	LocalVector<Slot> slots;
	int cur_slot = -1;

	bool ready = false;
	bool enabled = false;
	bool debug_colors = false;
	uint32_t doubles = 0;
	uint32_t vertex_total = 0, index_total = 0, node_total = 0;

	RID vbuf_pos, vbuf_attr, varray, ibuf, iarray, chunk_buf, mat_buf, hidden_buf;
	// (2026-12-20: the uploads the script asks for (people_time, set_hidden, sync_materials) are made in _cull, on the render
	// thread, so --render-thread separate works: from the main thread RD's buffer_update fails there, ~4,000 errors a second)
	Mutex upload_mutex;
	bool upload_people = false, upload_hidden = false, upload_mats = false;
	void _flush_uploads();
	RID sampler, shadow_sampler;
	RID cull_shader, cull_pipeline, draw_shader, mask_shader, depth_shader, tex_set;
	RID compact_shader, compact_pipeline, class_tab, range_buf;
	PackedFloat32Array ranges_in;
	uint32_t max_room = 0;
	int merge_bins = -1; // (FM3_STATIC_MERGE, 2026-12-15: 1 a class's bins drawn as one counted draw (compact.glsl), 0 one draw a bin)
	// (2026-12-12) the static world's own depth first (positions only, no colour), then each pixel shaded once (depth equal)
	bool prepass = false;
	int cone_cull = -1; // (FM3_STATIC_CONE, 2026-12-16: chunks whose every triangle faces away from the camera dropped in the cull)
	uint32_t cone_chunks = 0;
	double cone_agree = 0.0; // (the share of one-sided triangles whose winding agrees with their vertex normals; < 0.5: flipped)
	int cut_pre = -1; // (FM3_STATIC_CUTPRE, 2026-12-16: the fm3_baked cut-outs' depth first (their coverage alone), then shaded at equal depth)
	int skip_class = -1; // (FM3_STATIC_SKIPCLASS=<n>[+<n>...], tests: classes left out, read every 64 frames: what each costs)
	uint64_t skip_mask = 0;
	int draw_order = -1; // (FM3_STATIC_ORDER, 2026-12-15: 1, the default: class by class, its bins near to far after one pipeline bind (the track's draw
	// 1.02 -> 0.97 ms, same race, pictures equal); 0: bin by bin over all classes, as before)
	RD::VertexFormatID vformat = 0;
	HashMap<uint64_t, RID> pipelines;
	String last_error;

	// the 3D crowd (people_*.glsl)
	struct Person {
		float place[4], anim[4];
		uint32_t model, tex;
		float phase;
		uint32_t pad;
	};
	struct PeopleBlock {
		float dark[4], light[4], k[4], lod[4];
	};
	static constexpr int PEOPLE_LODS = 5; // (1329, 440, 149, 37 and 11 triangles in the game's files)
	struct PModel {
		Ref<Mesh> mesh[PEOPLE_LODS];
		uint32_t count = 0;
	};
	LocalVector<PModel> pmodels;
	LocalVector<Person> persons;
	LocalVector<Ref<Texture2D>> ptex;
	PeopleBlock pblock = {};
	bool people_ready = false;
	bool people_now = false; // (the view being drawn shows them)
	uint32_t pcmd_count = 0;
	RID pvbuf, pvarray, pibuf, piarray, pperson_buf, pblock_ub, pcmd_template, pcull_shader, pcull_pipeline, pdraw_shader, ptex_set, panim;
	RD::VertexFormatID pvformat = 0;
	HashMap<uint64_t, RID> ppipelines;
	Ref<Texture2D> panim_tex;
	uint32_t people_layers = 1;
	void _people_slot(Slot &s);
	void _people_draw(int64_t p_list, RD::FramebufferFormatID p_fmt, const Slot &s);
	bool _spirv(RD::ShaderStage p_stage, const String &p_dir, const PackedStringArray &p_files, const String &p_defs, Vector<RD::ShaderStageSPIRVData> &r_out);

	static const uint32_t BINS = 8; // distance bins a view's draws are sorted into, near to far (each doubles)
	static FM3Static *active;
	static void _hook_cull(RenderDataRD *p_rd, bool p_reverse_cull);
	void _occluders(Slot &s);
	void _slot_free(Slot &s);
	bool occlusion = true;
	// occluders: the solid meshes' large triangles in chunks of their own, one-sided first
	LocalVector<Chunk> occ_chunks;
	uint32_t occ_first[2] = {}, occ_count[2] = {}, occ_tris = 0;
	RID occ_ibuf, occ_iarray, occ_chunk_buf, occ_varray, occ_cull_shader, occ_cull_pipeline, occ_shader;
	RD::VertexFormatID occ_vformat = 0;
	HashMap<uint64_t, RID> occ_pipelines;
	RID hiz_shader0, hiz_shader1, hiz_pipeline0, hiz_pipeline1, hiz_none;
	static void _hook_draw(int64_t p_list, RID p_fb, RenderDataRD *p_rd, bool p_reverse_cull);
	void _cull(RenderDataRD *p_rd);
	void _draw(int64_t p_list, RID p_fb, bool p_reverse_cull);

	uint32_t _texture(const Variant &p_tex);
	void _fill_material(uint32_t p_i);
	RID _pipeline(uint32_t p_cls, RD::FramebufferFormatID p_fmt, bool p_reverse_cull, int p_pass);
	bool _compile(const String &p_dir);
	void _free_gpu();

protected:
	static void _bind_methods();

public:
	// A mesh of the static world: its first surface, its ShaderMaterial (fm3_baked: p_mode 0, or fm3_blend: the recipe),
	// two-sided, drawn with the cars' shadow, its render layers, cut out (Class::cut). Returns its node number (set_hidden), -1 = not taken.
	int add(const Ref<Mesh> &p_mesh, const Transform3D &p_xform, const Ref<ShaderMaterial> &p_mat, int p_mode, bool p_two_sided, bool p_car_shadow,
			int p_layers, int p_cut);
	// Builds the buffers, compiles the shaders in p_dir. "" or the error.
	String build(const String &p_dir, int p_chunk_tris);
	void set_enabled(bool p_on);
	bool get_enabled() const { return enabled; }
	void set_prepass(bool p_on) { prepass = p_on; }
	void set_occlusion(bool p_on) { occlusion = p_on; }
	bool get_occlusion() const { return occlusion; }
	bool get_prepass() const { return prepass; }
	// The hidden nodes (layouts, the PVS): one byte per node, 1 = hidden.
	void set_hidden(const PackedByteArray &p_hidden);
	// (2026-12-15) The game's levels of detail: each node's distance band, 5 floats a node (centre x y z, begin, end; begin and end
	// 0: always), measured from each view's camera to the centre in the cull (cull.glsl). Before build.
	void set_ranges(const PackedFloat32Array &p_ranges);
	// What every material shares (a Dictionary by the shader parameters' names).
	void set_globals(const Dictionary &p_g);
	// The cars' shadow windows: world x, z per car.
	void set_cars(const PackedVector2Array &p_cars, double p_full, double p_zero);
	void set_fog(const Color &p_color, const Vector4 &p_k);
	// The materials' parameters read again (after the viewer changed some).
	void sync_materials();
	// The crowd: a model = its three levels of detail (full, middle, simple); a person 10 floats: x, y, z, yaw, idle first /
	// frames, cheer first / frames, model, texture. people_build again replaces the last crowd.
	void people_clear();
	int people_add_model(const Ref<Mesh> &p_full, const Ref<Mesh> &p_mid, const Ref<Mesh> &p_low);
	int people_add_levels(const Array &p_meshes); // (the model's levels of detail, finest first; missing ones: the last given)
	int people_add_texture(const Ref<Texture2D> &p_tex);
	String people_build(const String &p_dir, const PackedFloat32Array &p_people, const Ref<Texture2D> &p_anim, int p_bones, int p_layers);
	void people_set(const Vector3 &p_dark, const Vector3 &p_light, double p_cheer_r, double p_px_full, double p_px_mid, bool p_mid_only);
	void people_set_far(double p_px_low, double p_px_tiny); // (below these heights on screen the fourth and the fifth level)
	void people_time(double p_frame);
	Dictionary stats();
	void clear();
	~FM3Static();
};
