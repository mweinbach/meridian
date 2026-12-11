from geo import *
from performance import pose_delta

def curve(data):
    d=vec(data)
    return PchipInterpolator(d[:,0],d[:,1:],axis=0)
def axisSamples(rows,columns,x=(0,1),y=(0,1)):
    return np.meshgrid(np.linspace(*x,columns),np.linspace(*y,rows))
def stack(x,y,z):return np.stack(np.broadcast_arrays(x,y,z),axis=-1)
def uv2(x,y):return np.stack(np.broadcast_arrays(x,y),axis=-1)
def mag(a):return np.sqrt((a*a).sum(-1,keepdims=True))
def N(a):return unit(a)
def bath(t):return np.sin(np.pi*np.clip(t,0,1))
def gauss(x,c,w):return np.exp(-np.square((x-c)/w))
def ridge(x,c,w):
    u=(x-c)/w
    return np.exp(-u*u)-.53*np.exp(-((u-1.47)*.93)**2)
def signedpow(x,n):
    # Smoothed at the axes so small offsets for zips and topstitching stay continuous.
    return x*(.002+x*x)**((n-1)*.5)
def shoulder_weights(p):
    x,y,z=p.T
    # A continuous zone of influence across the armhole. The finished
    # outer sleeve, collar facing, binding and stitch must share this sample.
    side=smooth(-.04,.04,x);dist=np.abs(x)
    reach=smooth(.074,.258,dist)*smooth(1.143,1.301,y)
    clavicle=reach*(1-.69*smooth(.125,.244,dist))*(.49+.29*smooth(1.297,1.434,y))
    arm=reach-clavicle
    lift=smooth(1.373,1.549,y)*(1-smooth(.074,.146,dist))
    head=lift*.146;throat=lift*.473
    return {40:1-reach-throat-head,1:throat,0:head,20:side*clavicle,19:side*arm,
            39:(1-side)*clavicle,38:(1-side)*arm}
def torso(p):
    y=p[:,1]
    h=smooth(.96,1.094,y);m=smooth(1.067,1.206,y);s=smooth(1.229,1.34,y)
    skirt=smooth(.988,.822,y)*(.865+.097*smooth(.08,.14,abs(p[:,0])))
    share=smooth(-.072,.072,p[:,0])
    upper=shoulder_weights(p)
    return {51:(1-h)*(1-skirt),46:share*skirt,50:(1-share)*skirt,42:h*(1-m),41:m*(1-s),
            **{k:s*v for k,v in upper.items()}}
def neck(p):
    return torso(p)
def sleeve(sign):
    j=19 if sign==1 else 38
    def skin(p):
        y=p[:,1];x=p[:,0]*sign
        elbow=smooth(1.084,1.23,y)
        return {j:elbow,j-1:1-elbow}
    return skin
def leg(sign):
    foot=44 if sign==1 else 48
    return lambda p:{foot:1-smooth(.108,.212,p[:,1]),foot+1:smooth(.108,.212,p[:,1])}
def full_basis(axis,up=None):
    axis=N(axis)
    if up is None:up=v3(0,1,0) if abs(axis[1])<.8 else v3(1,0,0)
    across=N(np.cross(up,axis));top=N(np.cross(axis,across))
    return across,top,axis
def interp_path(p,step):
    dist=np.r_[0,np.cumsum(norm(np.diff(p,axis=0)))]
    keep=np.r_[True,np.diff(dist)>1e-7]
    spline=CubicSpline(dist[keep],p[keep])
    d=np.linspace(0,dist[-1],max(2,round(dist[-1]/step)+1))
    return spline(d)
class Tailor:
    def __init__(self,actor,posed=False):
        self.actor=actor;self.e=actor.e;self.pieces={};self.posed=posed
        # Design the garment on a relaxed pose. Invert the same blended rigid
        # transform as the native sampler, including the joint translations.
        basis=pose_delta(actor,0)
        w=[None]*54
        def walk(i,m):
            q=actor.e.g['nodes'][i]
            local=trs(q)
            if 2<=i<=39:local[:3,:3]=actor.local_rotation(i,basis.get(i,np.eye(3)))
            w[i]=m@local
            for k in q.get('children',[]):walk(k,w[i])
        walk(51,np.eye(4))
        self.fit=np.asarray(w);self.P=self.fit[:,:3,3]
        self.transforms=self.fit[actor.joints]@np.linalg.inv(actor.W[actor.joints])
        self.q=Rot.from_matrix(self.transforms[:,:3,:3]).as_quat()
        delta=self.transforms[:,:3,3]
        real=self.q[:,:3]
        self.dq=.5*np.column_stack((delta*self.q[:,3:4]+np.cross(delta,real),-(delta*real).sum(axis=1)))
    def unpose(self,p,n,w):
        j=w['JOINTS_0'].astype(int)
        qr=self.q[j];qd=self.dq[j]
        same=np.sum(qr*qr[:,0:1],axis=-1)>=0
        blend=(w['WEIGHTS_0']*np.where(same,1.,-1.))[:,:,None]
        r=np.sum(qr*blend,axis=1);d=np.sum(qd*blend,axis=1)
        length=mag(r);r/=length;d/=length
        delta=2*(r[:,3:4]*d[:,:3]-d[:,3:4]*r[:,:3]-np.cross(d[:,:3],r[:,:3]))
        inv=Rot.from_quat(r).inv()
        return inv.apply(p-delta),inv.apply(n)
    def add(self,mat,p,t,uv,rig,normal=None):
        p=np.asarray(p,dtype=float).reshape(-1,3);t=np.asarray(t,dtype=int).reshape(-1,3)
        if callable(rig):w=self.actor.rig(rig(p))
        elif isinstance(rig,dict):w=rig
        else:w=self.actor.bind(rig,len(p))
        n=compute_normals(p,t) if normal is None else normal.reshape(-1,3)
        if self.posed:
            p,n=self.unpose(p,n,w)
        if np.any(norm(n)<.1):n[norm(n)<.1]=[0,0,1]
        attrs={'POSITION':p,'TEXCOORD_0':uv.reshape(-1,2),'NORMAL':n,**w}
        self.pieces.setdefault(mat,[]).append((attrs,t))
    def grid(self,mat,p,uv,rig,flip=False):
        rows,cols=p.shape[:2];tri=indices_grid(rows,cols,flip)
        self.add(mat,p,tri,uv,rig)
    def complete(self,name):
        prim=[]
        for mat,group in self.pieces.items():
            attrs={k:np.concatenate([a[k] for a,t in group]) for k in group[0][0]}
            current=0;indices=[]
            for a,t in group:
                indices.append(t+current);current+=len(a['POSITION'])
            prim.append(self.e.primitive(attrs,np.concatenate(indices),mat))
        self.pieces.clear()
        return self.e.mesh(name,prim,0)
    def pipe(self,mat,line,radius,rig,segments=6,repeat=None,axis=None,flatten=1):
        line=np.asarray(line)
        z=N(np.gradient(line,axis=0))
        if axis is not None:
            x=N(np.cross(axis,z))
        else:
            x=np.empty_like(z);x[0]=full_basis(z[0])[0]
            for i in range(1,len(x)):
                x[i]=x[i-1]-(z[i-1]+z[i])*(np.dot(x[i-1],z[i])/max(.0001,1+np.dot(z[i-1],z[i])))
                x[i]/=max(.0001,norm(x[i]))
        y=N(np.cross(z,x))
        t=np.linspace(0,2*pi,segments+1)[None,:,None]
        r=np.asarray(radius).reshape(-1,1,1)
        p=line[:,None,:]+r*(x[:,None]*np.cos(t)+y[:,None]*np.sin(t)*flatten)
        length=np.r_[0,np.cumsum(norm(np.diff(line,axis=0)))]
        uv=uv2(t[:,:,0]/(2*pi),length[:,None]/(repeat or max(.005,length[-1])))
        self.grid(mat,p,uv,rig)
    def stitches(self,mat,line,normal,rig,step=.0051,width=.00068):
        # Broken lengths of raised thread follow the seam tangents.
        line=interp_path(line,step)
        a,b=line[:-1],line[1:];d=b-a;count=len(a)
        if callable(normal):normal=normal((a+b)*.5)
        right=N(np.cross(d,normal))
        t=np.linspace(0,1,3)[None,:,None]
        centers=a[:,None]+d[:,None]*(.155+.69*t)
        centers+=np.asarray(normal).reshape(-1,1,3)*(.00018+.00024*np.sin(t*pi))
        side=right[:,None]*width*(.26+.29*np.sin(t*pi))
        p=np.stack((centers+side,centers-side),axis=2).reshape(-1,3)
        faces=(indices_grid(3,2)[None]+np.arange(count)[:,None,None]*6).reshape(-1,3)
        ns=np.repeat(np.broadcast_to(normal,(count,3)),6,axis=0)
        self.add(mat,p,faces,np.zeros((len(p),2)),rig,normal=ns)
    def turn(self,mat,center,axis,profile,rig,segments=24):
        x,y,z=full_basis(axis)
        section=vec(profile)
        rad=section[:,0,None,None];height=section[:,1,None,None]
        a=np.linspace(0,2*pi,segments+1)[None,:,None]
        ray=x*np.cos(a)+y*np.sin(a)
        p=vec(center)+z*height+ray*rad
        uv=uv2(a[:,:,0]/(2*pi),np.linspace(0,1,len(profile))[:,None])
        self.grid(mat,p,uv,rig)
    def snap(self,rim,dark,center,axis,size,rig):
        a=N(axis);s=size
        pr=np.array([[.98,-.17],[1,.018],[.89,.147],[.69,.171],[.65,.105],[.15,.093],[.013,.086]])*s
        self.turn(rim,center,a,pr,rig,24)
        self.turn(dark,center,a,np.array([[1.10,-.32],[1.097,-.05],[.97,.07],[.96,.043]])*s,rig,24)
        self.turn(dark,center,a,np.array([[.57,.12],[.54,.108],[.48,.115],[.46,.142]])*s,rig,20)
    def pad(self,mat,center,right,up,front,rig):
        # Slightly eased box with independent bevel normals, for cloth hardware.
        ax=np.array([right,up,front])
        for i in range(3):
            for sign in [-1,1]:
                a=ax[(i+1)%3];b=ax[(i+2)%3]
                u,v=axisSamples(2,2,(-1,1),(-1,1))
                p=center+ax[i]*sign+u[...,None]*a+v[...,None]*b
                self.grid(mat,p,uv2(u*.5+.5,v*.5+.5),rig,sign<0)
