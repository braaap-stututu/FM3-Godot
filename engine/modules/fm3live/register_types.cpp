#include "register_types.h"

#include "core/object/class_db.h"

#include "fm3_live.h"

void initialize_fm3live_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(FM3Live);
}

void uninitialize_fm3live_module(ModuleInitializationLevel p_level) {
}
