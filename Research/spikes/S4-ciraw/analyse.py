import numpy as np,glob,os,re
D=os.path.dirname(__file__)+'/o/'
def L(n,k):
    p=glob.glob(D+n+'_'+k+'_*.f32')[0]; w,h=map(int,re.search(r'_(\d+)x(\d+)',p).groups())
    return np.fromfile(p,'f4').reshape(h,w,4)[:,:,:3]
enc=lambda x:np.where(x<=.0031308,12.92*x,1.055*np.clip(x,1e-9,None)**(1/2.4)-.055)
E=lambda x:enc(np.clip(x,0,1))*255
print('file   io-def  clip%  edr>1% max   | detail(std) in clipped, after -2EV: io raw(edr) raw(m2) | WB resid 8bit mean/p95')
for n in sorted({os.path.basename(p)[:8] for p in glob.glob(D+'*')}):
    io,de,ed,m2,co=[L(n,k) for k in('io','def','edr','m2','cold')]
    par=np.abs(E(io)-E(de)).mean()
    c=(io>=.985).any(2); 
    # local detail: 5x5-ish gradient energy on luma
    def det(x):
        y=E(x)@[.2126,.7152,.0722]; g=np.abs(np.diff(y,axis=0))[:,:-1]+np.abs(np.diff(y,axis=1))[:-1]; return g[c[:-1,:-1]].mean() if c.any() else 0
    q=.25
    # white balance: best diagonal gains on the colder development -> default
    ok=(io<.9).all(2)&(io>.02).all(2)&(co<.95).all(2)
    g=[(co[:,:,i][ok]*de[:,:,i][ok]).sum()/(co[:,:,i][ok]**2).sum() for i in range(3)]
    d=np.abs(E(co*g)-E(de))[ok]
    print(n[4:],f'{par:6.2f} {100*c.mean():6.2f} {100*(ed>1).any(2).mean():6.2f} {ed.max():5.2f} | {det(io*q):.3f} {det(ed*q):.3f} {det(m2):.3f} | {d.mean():.2f} {np.percentile(d,95):.2f}  gains',np.round(g,2))
