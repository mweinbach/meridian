"""Offline geometry workshop. Vertex positions and rigs use glTF metres, +Y up, +Z character front."""
import json, struct, copy, math, sys
from pathlib import Path
from functools import lru_cache
import numpy as np
from scipy.spatial.transform import Rotation as Rot
from scipy.spatial import cKDTree
from scipy.interpolate import CubicSpline, PchipInterpolator
from math import sin,cos,sqrt,pi,exp,atan2,acos
Here = Path(__file__).resolve().parent
raw = Here / 'sources'
out = Here / 'stage'
out.mkdir(exist_ok=True)
v3 = lambda *a: np.array(a, dtype=np.float64)
def vec(x): return np.asarray(x,dtype=np.float64)
def norm(a): return np.linalg.norm(a,axis=-1)
def unit(a):
    a=np.asarray(a,dtype=float)
    return a/np.maximum(1e-16,norm(a)[...,None])
def mix(a,b,t): return a+(b-a)*t
def smooth(a,b,x):
    t=np.clip((x-a)/(b-a),0,1)
    return t*t*(3-2*t)
def rx(d): return Rot.from_euler('x',d,degrees=True).as_matrix()
def ry(d): return Rot.from_euler('y',d,degrees=True).as_matrix()
def rz(d): return Rot.from_euler('z',d,degrees=True).as_matrix()
def pose(t=(0,0,0),r=np.eye(3)):
    m=np.eye(4);m[:3,3]=t;m[:3,:3]=r
    return m
def trs(node):
    q=node.get("rotation",[0,0,0,1]);s=node.get('scale',[1,1,1]);t=node.get('translation',[0,0,0])
    return pose(t,Rot.from_quat(q).as_matrix()*s)
def project(points,xform):return np.asarray(points)@xform[:3,:3].T+xform[:3,3]
def padded(b,fill=b'\0'):return b+fill*((-len(b))%4)
DT={5126:'<f4',5125:'<u4',5123:'<u2',5121:'u1',5122:'<i2',5120:'i1'}
WT={'VEC2':2,'VEC3':3,'VEC4':4,'SCALAR':1,'MAT4':16}
class Source:
    def __init__(self,file):
        self.data=Path(file).read_bytes()
        n=struct.unpack_from('<I',self.data,12)[0]
        self.g=json.loads(self.data[20:20+n])
        self.data=memoryview(self.data)[28+n:]
    def values(self,id,t,component,count):
        view=self.g['bufferViews'][id['bufferView']]
        dt=np.dtype(DT[component]);n=WT[t]
        stride=view.get('byteStride',n*dt.itemsize)
        return np.ndarray((count,n),dtype=dt,buffer=self.data,offset=view.get('byteOffset',0)+id.get('byteOffset',0),strides=(stride,dt.itemsize))
    @lru_cache(None)
    def a(self,i):
        acc=self.g['accessors'][i];c=acc['componentType'];n=acc['count'];t=acc['type']
        val=self.values(acc,t,c,n).copy() if 'bufferView' in acc else np.zeros((n,WT[t]),dtype=DT[c])
        if 'sparse' in acc:
            s=acc['sparse'];idx=self.values(s['indices'],'SCALAR',s['indices']['componentType'],s['count']).flatten()
            val[idx]=self.values(s['values'],t,c,s['count'])
        if acc.get('normalized'):val=np.maximum(-1,val.astype(float)/np.iinfo(val.dtype).max)
        return val
    def prim(self,m,k=0):return self.g['meshes'][m]['primitives'][k]
    def attr(self,m,p,k):return self.a(self.prim(m,p)['attributes'][k]).astype(np.float64)
    def data_for(self,m,p=0):
        a=self.prim(m,p)
        return {k:self.a(i).astype(float) for k,i in a['attributes'].items() if k in ['POSITION','NORMAL','TEXCOORD_0','JOINTS_0','WEIGHTS_0']},self.a(a['indices']).astype(int).reshape(-1,3)
    def world(self):
        w=[None]*len(self.g['nodes'])
        def walk(i,m):
            n=self.g['nodes'][i];w[i]=m@trs(n)
            for child in n.get('children',[]):walk(child,w[i])
        for root in self.g['scenes'][self.g.get('scene',0)]['nodes']:walk(root,np.eye(4))
        return np.asarray(w)
def compute_normals(p,tri,merge=True):
    # Smooth across duplicated UV seams, preserving true edges via separate meshes.
    if merge:
        _,ids=np.unique(np.round(p*1e6).astype('int64'),axis=0,return_inverse=True)
    else:ids=np.arange(len(p))
    a,b,c=p[tri].transpose(1,0,2)
    fn=np.cross(b-a,c-a)
    accum=np.zeros_like(p,dtype=np.float64)
    for i in range(3):np.add.at(accum,ids[tri[:,i]],fn)
    return unit(accum[ids])
def crop_mesh(attrs,tri,keep):
    chosen=tri[keep]
    used,inv=np.unique(chosen,return_inverse=True)
    return {k:val[used] for k,val in attrs.items()},inv.reshape(-1,3),used
def indices_grid(rows,cols,flip=False):
    c=np.arange(rows*cols).reshape(rows,cols)
    a,b,d,e=c[:-1,:-1],c[:-1,1:],c[1:,:-1],c[1:,1:]
    t=np.stack((a,b,d,b,e,d),axis=2).reshape(-1,3)
    return t[:,::-1] if flip else t
def smooth_quaternions(q):
    q=np.array(q,dtype=float)
    for i in range(1,len(q)):
        if (q[i-1]@q[i])<0:q[i]*=-1
    return q
class Export:
    def __init__(self,name='Meridian'):
        self.name=name
        self.g={'asset':{'version':'2.0','generator':'Meridian workshop'},'scene':0,'scenes':[{'name':name,'nodes':[]}],
                'nodes':[],'skins':[],'meshes':[],'materials':[],'textures':[],'images':[],'bufferViews':[],'accessors':[],'animations':[]}
        self.b=bytearray();self.images={};self.materials={};self.parts=[]
    def put(self,key,o):
        i=len(self.g[key]);self.g[key].append(o);return i
    def view(self,b):
        data=padded(bytes(b));v={'buffer':0,'byteOffset':len(self.b),'byteLength':len(b)}
        self.b.extend(data)
        return self.put('bufferViews',v)
    def access(self,a,component=5126,bounds=False,sparse=False):
        a=np.ascontiguousarray(a,dtype=DT[component]);a=a.reshape(len(a),-1)
        if not np.isfinite(a).all():raise ValueError("non-finite attribute")
        n=a.shape[1];tag={v:k for k,v in WT.items()}[n]
        d={'componentType':component,'count':len(a),'type':tag}
        if bounds: d.update(min=a.min(0).tolist(),max=a.max(0).tolist())
        nz=np.flatnonzero((a!=0).any(axis=1)) if sparse else None
        if sparse and len(nz)<len(a)*.7:
            if len(nz):
                it=5123 if len(a)<65536 else 5125
                d['sparse']={'count':len(nz),'indices':{'bufferView':self.view(nz.astype(DT[it]).tobytes()),'componentType':it},'values':{'bufferView':self.view(a[nz].tobytes())}}
        else:d['bufferView']=self.view(a.tobytes())
        return self.put('accessors',d)
    def texture(self,file):
        p=str(file)
        if p not in self.images:
            suffix=Path(file).suffix[1:].replace('jpg','jpeg')
            self.images[p]=self.put('textures',{'source':self.put('images',{'name':Path(file).stem,'bufferView':self.view(Path(file).read_bytes()),'mimeType':'image/'+suffix})})
        return {'index':self.images[p]}
    def material(self,name,color=(1,1,1),rough=.65,metal=0,base=None,normal=None,orm=None,kind=None,alpha=0,emit=None,normalGain=1):
        if name in self.materials:return self.materials[name]
        pbr={'baseColorFactor':list(color)+[1],'metallicFactor':metal,'roughnessFactor':rough}
        material={'name':name,'pbrMetallicRoughness':pbr}
        if base:pbr['baseColorTexture']=self.texture(base)
        if normal: material['normalTexture']={**self.texture(normal),'scale':normalGain}
        if orm: pbr['metallicRoughnessTexture']=material['occlusionTexture']=self.texture(orm)
        if kind:material['extras']={'meridianShading':kind}
        if alpha:material.update(alphaMode='MASK',alphaCutoff=alpha)
        if emit:material['emissiveFactor']=list(emit)
        self.materials[name]=self.put('materials',material)
        return self.materials[name]
    def primitive(self,attrs,indices,material,targets=None):
        count=len(attrs['POSITION'])
        assert np.min(indices)>=0 and np.max(indices)<count
        assert all(len(v)==count for v in attrs.values())
        p={'indices':self.access(np.reshape(indices,(-1,1)),5123 if count<65536 else 5125),'material':material}
        p['attributes']={k:self.access(a,5121 if k=='JOINTS_0' else 5126,k=='POSITION') for k,a in attrs.items()}
        if targets:p['targets']=[{k:self.access(v,5126,k=='POSITION',sparse=True) for k,v in t.items()} for t in targets]
        return p
    def mesh(self,name,primitives,skin=None,shapes=None):
        m={'name':name,'primitives':primitives}
        if shapes:m.update(weights=[0]*len(shapes),extras={'targetNames':shapes})
        i=self.put('meshes',m)
        node={'name':name,'mesh':i}
        if skin is not None:node['skin']=skin
        n=self.put('nodes',node)
        self.g['scenes'][0]['nodes'].append(n)
        self.parts.extend(self.g['materials'][p['material']]['name'] for p in primitives)
        return n
    def track(self,clip,node,path,times,values,mode='LINEAR'):
        if isinstance(clip,str):
            anim=next((a for a in self.g['animations'] if a['name']==clip),None)
            if anim is None:
                anim={'name':clip,'channels':[],'samplers':[]}
                self.g['animations'].append(anim)
        else:anim=clip
        if path=='rotation':values=smooth_quaternions(values)
        if path=='weights':values=np.asarray(values).reshape(-1,1)
        assert np.all(np.diff(times)>0)
        sampler={'input':self.access(np.asarray(times).reshape(-1,1),bounds=True),'output':self.access(values),'interpolation':mode}
        anim['channels'].append({'sampler':len(anim['samplers']),'target':{'node':node,'path':path}})
        anim['samplers'].append(sampler)
    def save(self,p):
        g={k:v for k,v in self.g.items() if v!=[]}
        g['buffers']=[{'byteLength':len(self.b)}]
        j=padded(json.dumps(g,separators=(',',':'),allow_nan=False).encode(),b' ')
        with open(p,'wb') as f:
            f.write(struct.pack('<4sIIII',b'glTF',2,28+len(j)+len(self.b),len(j),0x4E4F534A))
            f.write(j);f.write(struct.pack('<II',len(self.b),0x004E4942));f.write(self.b)
        print(Path(p).name,len(self.b),len(self.parts),'parts,',sum(g['accessors'][r['indices']]['count']//3 for m in g['meshes'] for r in m['primitives']),'triangles')
def fixed_joint(n,j):
    inds=np.zeros((n,4),dtype='uint8');inds[:,0]=j
    weights=np.zeros((n,4));weights[:,0]=1
    return {'JOINTS_0':inds,'WEIGHTS_0':weights}
def weights_for(values):
    w=np.column_stack([v for v in values.values()])
    ids=np.array(list(values.keys()))
    if w.ndim!=2:raise ValueError(w.shape)
    order=np.argsort(-w,axis=1)[:,:4]
    weight=np.take_along_axis(w,order,axis=1)
    idx=ids[order]
    if order.shape[1]<4:
        diff=4-order.shape[1]; weight=np.pad(weight,((0,0),(0,diff)));idx=np.pad(idx,((0,0),(0,diff)))
    weight/=weight.sum(axis=1,keepdims=True)
    return {'JOINTS_0':idx,'WEIGHTS_0':weight}
