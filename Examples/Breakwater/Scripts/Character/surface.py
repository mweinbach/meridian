from geo import *
class Front:
    """Nearest point on a frontal skin projection. Retain triangle coordinates
       so eyebrows and lashes can inherit the face's sparse morph targets."""
    def __init__(self,verts,faces,zmin=0):
        self.p=verts
        self.t=faces[(verts[faces][:,:,2].max(1)>zmin)]
        abc=verts[self.t][:,:,:2]
        mat=(abc[:,:2]-abc[:,2,None]).transpose(0,2,1)
        keep=abs(np.linalg.det(mat))>1e-15
        self.t=self.t[keep]
        self.mat=np.linalg.inv(mat[keep])
        self.base=abc[keep,2]
        self.tree=cKDTree(abc[keep].mean(1))
    def project(self,xy):
        xy=np.array(xy).reshape(-1,2)
        ids=self.tree.query(xy,k=min(42,len(self.t)))[1]
        q=np.einsum('nkij,nkj->nki',self.mat[ids],xy[:,None,:]-self.base[ids])
        w=np.concatenate([q,(1-q.sum(-1))[...,None]],axis=-1)
        idx=self.t[ids];z=np.sum(w*self.p[idx,2],axis=2)
        weights=w.min(axis=2)
        v=np.argmax(np.where(weights>=-1e-5,z,weights-3),axis=1)
        rows=np.arange(len(ids))
        return idx[rows,v],w[rows,v],weights[rows,v]>-1e-5
    def points(self,xy):
        i,w,valid=self.project(xy)
        p=np.einsum('nkj,nk->nj',self.p[i],w)
        p[~valid,2]=-1
        return p
def eye_height(delta):
    r2=np.sum((delta/np.array([.01466,.01462]))**2,axis=-1)
    return np.where(r2<1,.04676+np.sqrt(np.maximum(0,1-r2))*.01549,-10.)
def lid(face,x,side):
    ys=np.linspace(1.623,1.647,154)
    xy=np.stack([np.repeat(x,len(ys)),np.tile(ys,len(x))],axis=1)
    center=np.array([.03347*side,1.63441])
    p=face.points(xy)
    z_eye=eye_height(xy-center)
    visible=((z_eye>p[:,2])&(z_eye>.043)).reshape(len(x),-1)
    a=np.argmax(visible,axis=1)
    b=visible.shape[1]-1-np.argmax(visible[:,::-1],axis=1)
    return ys[a],ys[b],(a<b)&visible.any(axis=1)
if __name__=='__main__':
    g=Source(raw/'vitruvian_head.glb')
    a,t=g.data_for(6)
    f=Front(a['POSITION'],t,.032)
    x=np.arange(.019,.048,.001)
    lo,hi,good=lid(f,x,1)
    print(np.round(np.column_stack([x,lo,hi,f.points(np.column_stack([x,hi+.0006]))[:,2],good])*1000,2))
    for y in [1.647,1.652,1.655]:
        print(y, np.round(f.points(np.column_stack([x,np.full_like(x,y)]))[::3,2],4))
