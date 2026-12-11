from geo import *
from surface import Front
import copy

# Only the bind skeleton and geometry are imported. All of the timing, poses,
# animation curves, garment tailoring and facial hair are authored for this scene.
class Keeper:
    def __init__(self):
        self.head=h=Source(raw/'vitruvian_head.glb')
        self.body=b=Source(raw/'vitruvian_body.glb')
        self.e=e=Export('Mara | Keeper of the North Breakwater')
        self.W=W=list(b.world()[:52])
        nodes=copy.deepcopy(b.g['nodes'][:52])
        for n in nodes:n['name']=n['name'].removeprefix('mixamorig:')
        self.joints=ids=b.g['skins'][0]['joints'][:]
        for i in (0,1):
            loc=np.array(h.g['nodes'][i]['translation'])
            local=np.linalg.inv(W[0])@pose(loc)
            eye=len(nodes);ids.append(eye);W.append(pose(loc))
            nodes.append(dict(name=['RightEye','LeftEye'][i],translation=local[:3,3].tolist(),rotation=Rot.from_matrix(local[:3,:3]).as_quat().tolist()))
            nodes[0].setdefault('children',[]).append(eye)
        self.W=np.asarray(W);self.P=self.W[:,:3,3];self.R=Rot.from_matrix(self.W[:,:3,:3]).as_matrix()
        self.parents={j:i for i,n in enumerate(nodes) for j in n.get('children',[])}
        self.names={n['name']:i for i,n in enumerate(nodes)}
        e.g['nodes']=nodes
        e.g['scenes'][0]['nodes'].append(51)
        inv=np.linalg.inv(self.W[ids])
        inv[:,3,:]=[0,0,0,1]
        e.g['skins']=[{'name':'Keeper','skeleton':51,'joints':ids,'inverseBindMatrices':e.access(inv.transpose(0,2,1).reshape(-1,16))}]
        self.channels=[]
        self.faceTargets=[0,10,12,13,14,15,16,17,20,23]
        self.tnames={i:h.g["meshes"][6]["extras"]["targetNames"][i] for i in self.faceTargets}
        self.tnames.update({0:'Jaw',10:'Ponder',12:'Smile',13:'BrowUpL',14:'BrowUpR',15:'BrowInL',16:'BrowInR',17:'Blink',20:'Squint',23:'LipsTogether'})
    def rig(self,w):
        return weights_for({self.joints.index(k):val for k,val in w.items()})
    def bind(self,node,n):return fixed_joint(n,self.joints.index(node))
    def from_body(self,points):
        if not hasattr(self,'tree'):
            self.body_skin=self.body.data_for(0)[0];self.tree=cKDTree(self.body_skin['POSITION'])
        nearest=self.tree.query(points,k=1)[1]
        return {key:self.body_skin[key][nearest] for key in ('JOINTS_0','WEIGHTS_0')}
    def morph_mesh(self,name,primitives,targets,values=None):
        node=self.e.mesh(name,primitives,skin=0,shapes=[self.tnames[i] for i in targets])
        self.channels.append((node,targets))
        if values:self.e.g['meshes'][-1]['weights']=values
        return node
    def fabric(self,key,label,kind='fabric',tint=(1,1,1),rough=1,normalGain=1):
        def file(tag):
            if key=='Drill':return out/'Cotton'/(tag+'.png')
            return out/f'{key}-{tag}.png'
        return self.e.material(label,color=tint,base=file('color'),normal=file('normal'),orm=file('orm'),kind=kind,rough=rough,metal=1,normalGain=normalGain)
    def local_rotation(self,node,delta):
        parent=self.parents.get(node)
        axes=self.R[parent] if parent is not None else np.eye(3)
        return axes.T@delta@self.R[node]

if __name__=='__main__':
    from portrait import make_portrait
    from performance import performance
    actor=Keeper()
    make_portrait(actor,subdivide='-low' not in sys.argv)
    if '-coat' in sys.argv or '-all' in sys.argv:
        from tailoring import coat
        coat(actor)
    if '-all' in sys.argv or '-body' in sys.argv:
        from uniform import uniform
        uniform(actor)
    if '-scalp' in sys.argv or '-all' in sys.argv:
        from scalp import hairline
        hairline(actor)
    performance(actor)
    from locomotion import cycles
    cycles(actor)
    if '-all' in sys.argv:
        from actions import interactions
        interactions(actor)
    actor.e.g['skins'][0]['extras']={'meridianSkinning':'dualQuaternion'}
    actor.e.save(out/('Fitted.glb' if '-fitted' in sys.argv else 'Mara.glb'))
    print(' | '.join(str(i)+':'+name for i,name in enumerate(actor.e.parts)))
