#include "register_types.h"

#include "core/object/class_db.h"

#include "fm3_cabin.h"
#include "fm3_live.h"
#include "fm3_post.h"
#include "fm3_static.h"

void initialize_fm3live_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FM3Live);
	GDREGISTER_CLASS(FM3Static);
	GDREGISTER_CLASS(FM3Post);
	GDREGISTER_CLASS(FM3Cabin);
}

void uninitialize_fm3live_module(ModuleInitializationLevel p_level) {
}
