"""Replay a frame log's recorded steps (FM3_FRAME_LOG: <csv>, .steps.csv, .mount.csv) through the driving camera with other
smoothing, per view: how evenly the picture turns (pixels at 1440p), how evenly the car moves in it (mm a frame), and how far
it gets from the game's own camera. python tools/camera_replay.py <frames.csv> (world_view.gd _own_cam, 2026-12-20)"""
import sys,numpy as np
N={0x8200206C:'cockpit',0x82034FC4:'cockpit',0x82001FF4:'hood',0x82001F7C:'bumper',0x82001C74:'chase near',0x82001DB4:'chase far'}
BODY={'cockpit','hood','bumper'}
f=sys.argv[1]; d=np.loadtxt(f,delimiter=','); m=np.loadtxt(f+'.mount.csv',delimiter=','); s=np.loadtxt(f+'.steps.csv',delimiter=',')
K=1440/2/np.tan(np.radians(51.3)/2); t=m[:,0]; sh=d[:,6]-d[:,7]-d[:,8]; new=d[:,9]; v=m[:,18].astype(np.int64)
nrm=lambda a:a/np.linalg.norm(a,axis=-1,keepdims=True)
def ortho(Y,Z): Z=nrm(Z); X=nrm(np.cross(Y,Z)); return np.stack([X,np.cross(Z,X),Z],-1)
R=ortho(m[:,11:14],m[:,14:17]); F=m[:,8:11]
ix=np.clip(np.searchsorted(s[:,1],t-1e-7),0,len(s)-1); C=s[ix,4:7]; Rc=ortho(s[ix,10:13],s[ix,13:16])
def level(R): b=R[...,2]; a=np.arctan2(b[...,0],b[...,2]); c,z=np.cos(a),np.sin(a); o=np.zeros_like(a); return np.stack([np.stack([c,o,z],-1),np.stack([o,o+1,o],-1),np.stack([-z,o,c],-1)],-2)
def at(V,i,a): return V[i]+(V[i]-V[i-1])*a
P=lambda x,q=(50,95,99):np.percentile(np.abs(x),q).round(3)
cuts=np.r_[0,np.nonzero(np.diff(v))[0]+1,len(v)]
for p,q in zip(cuts[:-1],cuts[1:]):
    if q-p<1500: continue
    n=N.get(int(v[p]),'?'); G=R[p:q] if n in BODY else level(R[p:q]); Fp=F[p:q]; tp=t[p:q]; Cp=C[p:q]; Rp=Rc[p:q]
    rel=np.einsum('nji,nj->ni',G,Cp-Fp); rr=np.einsum('nji,njk->nik',G,Rp)
    k=(new>tp[40])&(sh<tp[-3]); qsh=sh[k]; i=np.clip(np.searchsorted(tp,new[k]+1e-7)-1,2,len(tp)-1)   # newest whole step
    a=((qsh-tp[i])/(1/360))[:,None]
    def shown(G,Fp): return ortho(at(G[:,:,1],i,a),at(G[:,:,2],i,a)),at(Fp,i,a)
    Gs,Fs=shown(G,Fp)
    jt=np.clip(np.searchsorted(tp,qsh)-1,0,len(tp)-2); b=((qsh-tp[jt])/(tp[jt+1]-tp[jt]))[:,None]
    Ct=Cp[jt]*(1-b)+Cp[jt+1]*b; Rt=ortho(Rp[jt][:,:,1]*(1-b)+Rp[jt+1][:,:,1]*b,Rp[jt][:,:,2]*(1-b)+Rp[jt+1][:,:,2]*b)
    def rep(lab,Rs,Cs):
        z=Rs[:,:,2]; pj=np.diff(np.einsum('ij,ij->i',z[1:],Rs[:-1,:,1]))*K; yj=np.diff(np.einsum('ij,ij->i',z[1:],Rs[:-1,:,0]))*K
        mj=np.linalg.norm(np.diff(Cs,n=2,axis=0),axis=1)*1e3
        dev=np.degrees(np.arccos(np.clip(np.einsum('ij,ij->i',z,Rt[:,:,2]),-1,1)))
        # the car against the camera: where the car sits in the picture, frame to frame
        rp=np.einsum('nji,nj->ni',Rs,Fs+0-Cs); cj=np.linalg.norm(np.diff(rp,n=2,axis=0),axis=1)*1e3
        print(f'  {lab:26s} pitch {P(pj)} yaw {P(yj)} place mm {P(mj)} car in view mm {P(cj)} | off the game p95 {np.percentile(dev,95):.2f} deg {np.percentile(np.linalg.norm(Cs-Ct,axis=1),95)*1e3:.0f} mm')
    print(n,f'{tp[-1]-tp[0]:.1f} s')
    rep('true',Rt,Ct)
    rep("game's, as shown",*shown(Rp,Cp))
    for hz in ((.8,) if n=='cockpit' else (.8,2,4,8)):
        for ex in (0,1):
            kk=1-np.exp(-2*np.pi*hz/360); o=np.empty_like(rel); rs=np.empty_like(rr); vo=np.zeros_like(rel); vr=np.zeros_like(rr)
            o[0]=rel[0]; rs[0]=rr[0]
            for w in range(1,len(rel)):
                o[w]=o[w-1]+(rel[w]-o[w-1])*kk; rs[w]=rs[w-1]+(rr[w]-rs[w-1])*kk
                vo[w]=o[w]-o[w-1]; vr[w]=rs[w]-rs[w-1]
            oo=o[i]+vo[i]*a*ex; R2=rs[i]+vr[i]*a[:,:,None]*ex
            R2=np.einsum('nij,njk->nik',Gs,ortho(R2[:,:,1],R2[:,:,2]))
            rep(f'own {hz} Hz'+(' carried on' if ex else ''),R2,Fs+np.einsum('nij,nj->ni',Gs,oo))
