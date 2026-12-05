// LibGodot host (2026-12-05, the user: "do a library build first, measure performance and load therein"): runs the
// viewer from Godot built as a library (godot.windows.template_release.x86_64.dll, scons library_type=shared_library)
// instead of Godot's own executable. The first step toward the game hosting Godot in its own process: this program is
// what fm3.exe would do (load the DLL, create the instance with the viewer's command line, start it, drive its frames).
// Its arguments are Godot's, as for Godot_v4.7.2-stable_win64.exe:
//   Godot_libhost.exe --path <frame-ir\godot> -s res://viewer/world_view.gd -- --gltf <abs> --lit --live 7342 ...
// The DLL is looked for beside this program (FM3_LIBGODOT=<path> names another). Named Godot* on purpose: the game's
// one-window mode (FM3_GODOT_WINDOW) and the live tests find the viewer by that name.
// Build (tools\libhost\build.cmd): cl /O2 /EHsc libhost.cpp /Fe:Godot_libhost.exe
#include <windows.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>

// The few GDExtension types used here (core/extension/gdextension_interface.gen.h, Godot 4.7.2)
typedef void* GDExtensionObjectPtr;
typedef void* GDExtensionMethodBindPtr;
typedef void (*GDExtensionInterfaceFunctionPtr)();
typedef GDExtensionInterfaceFunctionPtr (*GDExtensionInterfaceGetProcAddress)(const char* p_function_name);
typedef uint8_t GDExtensionBool;
typedef int64_t GDExtensionInt;
struct GDExtensionInitialization
{
    int minimum_initialization_level;
    void* userdata;
    void (*initialize)(void* userdata, int p_level);
    void (*deinitialize)(void* userdata, int p_level);
};
typedef GDExtensionBool (*GDExtensionInitializationFunction)(GDExtensionInterfaceGetProcAddress, void* p_library,
                                                              GDExtensionInitialization* r_initialization);
typedef GDExtensionObjectPtr (*CreateInstance)(int, char**, GDExtensionInitializationFunction);
typedef void (*DestroyInstance)(GDExtensionObjectPtr);
typedef void (*StringNameNewWithLatin1Chars)(void* r_dest, const char* p_contents, GDExtensionBool p_is_static);
typedef GDExtensionMethodBindPtr (*ClassdbGetMethodBind)(const void* p_classname, const void* p_methodname, GDExtensionInt p_hash);
typedef void (*ObjectMethodBindPtrcall)(GDExtensionMethodBindPtr, GDExtensionObjectPtr, const void* const* p_args, void* r_ret);

static GDExtensionInterfaceGetProcAddress g_getProc = nullptr;

static void NoLevel(void*, int) {}

static GDExtensionBool Init(GDExtensionInterfaceGetProcAddress getProc, void*, GDExtensionInitialization* init)
{
    g_getProc = getProc;
    init->minimum_initialization_level = 0; // (core: nothing of ours to register)
    init->userdata = nullptr;
    init->initialize = NoLevel;
    init->deinitialize = NoLevel;
    return 1;
}

int main(int argc, char** argv)
{
    char exe[MAX_PATH] = {};
    GetModuleFileNameA(nullptr, exe, MAX_PATH);
    std::string dll = exe;
    dll = dll.substr(0, dll.find_last_of("\\/") + 1) + "godot.windows.template_release.x86_64.dll";
    if (const char* e = getenv("FM3_LIBGODOT"); e && *e)
        dll = e;
    const LARGE_INTEGER t0 = [] { LARGE_INTEGER t; QueryPerformanceCounter(&t); return t; }();
    HMODULE lib = LoadLibraryA(dll.c_str());
    if (!lib)
    {
        fprintf(stderr, "libhost: cannot load %s (error %lu)\n", dll.c_str(), GetLastError());
        return 1;
    }
    auto create = reinterpret_cast<CreateInstance>(GetProcAddress(lib, "libgodot_create_godot_instance"));
    auto destroy = reinterpret_cast<DestroyInstance>(GetProcAddress(lib, "libgodot_destroy_godot_instance"));
    if (!create || !destroy)
    {
        fprintf(stderr, "libhost: %s has no libgodot_create_godot_instance\n", dll.c_str());
        return 1;
    }
    GDExtensionObjectPtr inst = create(argc, argv, Init);
    if (!inst || !g_getProc)
    {
        fprintf(stderr, "libhost: the Godot instance was not created\n");
        return 1;
    }
    auto snew = reinterpret_cast<StringNameNewWithLatin1Chars>(g_getProc("string_name_new_with_latin1_chars"));
    auto getBind = reinterpret_cast<ClassdbGetMethodBind>(g_getProc("classdb_get_method_bind"));
    auto ptrcall = reinterpret_cast<ObjectMethodBindPtrcall>(g_getProc("object_method_bind_ptrcall"));
    uint64_t cls = 0, mStart = 0, mIter = 0; // (StringName: one pointer)
    snew(&cls, "GodotInstance", 1);
    snew(&mStart, "start", 1);
    snew(&mIter, "iteration", 1);
    // (hashes from --dump-extension-api of 4.7.2: bool start(), bool iteration())
    GDExtensionMethodBindPtr start = getBind(&cls, &mStart, 2240911060);
    GDExtensionMethodBindPtr iter = getBind(&cls, &mIter, 2240911060);
    if (!start || !iter)
    {
        fprintf(stderr, "libhost: GodotInstance.start / iteration not found\n");
        return 1;
    }
    GDExtensionBool ok = 0;
    ptrcall(start, inst, nullptr, &ok);
    LARGE_INTEGER t1, f;
    QueryPerformanceCounter(&t1);
    QueryPerformanceFrequency(&f);
    printf("libhost: Godot started from %s in %.0f ms\n", dll.c_str(), 1000.0 * double(t1.QuadPart - t0.QuadPart) / double(f.QuadPart));
    fflush(stdout);
    if (!ok)
    {
        fprintf(stderr, "libhost: GodotInstance.start failed\n");
        destroy(inst);
        return 1;
    }
    // (Main::iteration returns true once the engine wants to quit: the window closed, get_tree().quit())
    for (;;)
    {
        GDExtensionBool quit = 0;
        ptrcall(iter, inst, nullptr, &quit);
        if (quit)
            break;
    }
    destroy(inst);
    return 0;
}
