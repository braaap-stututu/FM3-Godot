# the AMD card's clocks, load, power, temperatures from its driver (read only): gpuclk.py [seconds] [step]
# (adapter 5 = the RX 7900 XTX on the first PC, 2026-12-13; during a bench: 3.0 GHz, 98 %, 360 W)
import ctypes as C,sys,time
d=C.WinDLL('atiadlxx.dll'); CB=C.WINFUNCTYPE(C.c_void_p,C.c_int); m=C.cdll.msvcrt; m.malloc.restype=C.c_void_p
cb=CB(lambda n:m.malloc(n)); ctx=C.c_void_p(); print('create',d.ADL2_Main_Control_Create(cb,1,C.byref(ctx)))
class Out(C.Structure): _fields_=[('size',C.c_int),('s',(C.c_int*2)*256)]
N={1:'gfx MHz',2:'mem MHz',3:'soc',8:'edge C',9:'mem C',19:'gfx %',20:'mem %',73:'board W',27:'hotspot C'}
sec=float(sys.argv[1]) if len(sys.argv)>1 else 1; step=float(sys.argv[2]) if len(sys.argv)>2 else 1
n=C.c_int(); d.ADL2_Adapter_NumberOfAdapters_Get(ctx,C.byref(n)); ok=None
t=time.time()
ok=5
while time.time()-t<sec:
    o=Out(); d.ADL2_New_QueryPMLogData_Get(ctx,ok,C.byref(o)); print('%.1f'%(time.time()-t),{v:o.s[k][1] for k,v in N.items() if o.s[k][0]},flush=True); time.sleep(step)
