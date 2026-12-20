"""The shown camera of a frame log against the game's, view by view (stageb_race.ps1 -Cycle): mean and p95 distance, p95 angle,
and the pitch unevenness of both. python tools/camera_views.py <frames.csv> (2026-12-20)"""
import sys,numpy as np
N={0x8200206C:'cockpit',0x82034FC4:'cockpit2',0x82001FF4:'hood',0x82001F7C:'bumper',0x82001C74:'chase near',0x82001DB4:'chase far'}
f=sys.argv[1]; d=np.loadtxt(f,delimiter=','); s=np.loadtxt(f+'.steps.csv',delimiter=','); m=np.loadtxt(f+'.mount.csv',delimiter=',')
K=1440/2/np.tan(np.radians(51.3)/2); t=s[:,1]; sh=d[:,6]-d[:,7]-d[:,8]; j=np.clip(np.searchsorted(t,sh)-1,0,len(t)-2); a=np.clip((sh-t[j])/(t[j+1]-t[j]),0,1)[:,None]
C=s[j,4:7]*(1-a)+s[j+1,4:7]*a; X,Y,Z=(s[j,k:k+3] for k in (7,10,13)); e=d[:,10:13]-C; z=d[:,19:22]
P=lambda v,q=(50,95,99):np.percentile(np.abs(v),q).round(2)
jit=lambda Z,Y:np.r_[0,0,np.diff(np.einsum('ij,ij->i',Z[1:],Y[:-1]))]*K
js=jit(z,d[:,16:19]); gj=jit(s[:,13:16],s[:,10:13]); mj=np.r_[0,0,np.linalg.norm(np.diff(d[:,10:13],n=2,axis=0),axis=1)]*1e3
v=m[:,18].astype(np.int64); cuts=np.r_[0,np.nonzero(np.diff(v))[0]+1,len(v)]
for p,q in zip(cuts[:-1],cuts[1:]):
    t0,t1=m[p,0],m[q-1,0]; k=(sh>t0+.15)&(sh<t1-.05); g=(t>t0+.05)&(t<t1-.05)
    if k.sum()<50: continue
    E=[np.einsum('ij,ij->i',e,A)[k]*1e3 for A in (X,Y,Z)]; A=[np.degrees(np.einsum('ij,ij->i',z,B)[k]) for B in (X,Y)]
    print(f'{N.get(int(v[p]),hex(int(v[p]))):10s} {t1-t0:5.1f} s | from the game\'s, mm right/up/back mean',*(f'{x.mean():6.1f}' for x in E),'p95',*(P(x,95) for x in E),'| yaw/pitch deg p95',*(P(x,95) for x in A),'| pitch jerk px ours',P(js[k]),'game',P(gj[g]),'| place mm',P(mj[k]))
