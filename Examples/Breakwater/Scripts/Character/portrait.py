from geo import *
from surface import Front

def subdivide_skin(a,t,targets):
    # Cubic edge interpolation rounds silhouettes while UV seams and the
    # measured contours of the mouth and eyelids stay on their original points.
    edges,idx=np.unique(np.sort(t[:,[[0,1],[1,2],[2,0]]],axis=2).reshape(-1,2),axis=0,return_inverse=True)
    l,r=edges.T;nr=len(a['POSITION'])
    def mid(p,n):
        delta=p[r]-p[l]
        b=(delta*n[r]).sum(1)[:,None]*n[r]-(delta*n[l]).sum(1)[:,None]*n[l]
        return (p[l]+p[r])*.5+b*.105
    def full(p,n):
        return np.vstack((p,mid(p,n))), np.vstack((n,unit(n[l]+n[r])))
    p=a['POSITION'];n=a['NORMAL']
    pos,ns=full(p,n)
    for target in targets:
        alt,morf=full(p+target['POSITION'],n+target['NORMAL'])
        target['POSITION']=alt-pos;target['NORMAL']=morf-ns
    a['POSITION']=pos;a['NORMAL']=ns
    uv=a['TEXCOORD_0'];a['TEXCOORD_0']=np.vstack((uv,(uv[l]+uv[r])*.5))
    i,j,k=t.T;ij,jk,ki=idx.reshape(-1,3).T+nr
    return np.column_stack((i,ij,ki,ij,j,jk,ki,jk,k,ij,jk,ki)).reshape(-1,3)

def make_portrait(actor,subdivide=True):
    e=actor.e;source=actor.head
    skin=e.material('Skin • windburn and freckles',color=(1,.986,.967),rough=1,base=raw/'vit_face_bc.png',
                    normal=raw/'vit_face_n.png',orm=out/'complexion-orm.png',kind='skin',normalGain=1.18)
    mouth=e.material('Mouth • interior',color=(.064,.012,.013),rough=.43,kind='skin')
    a,t=source.data_for(6)
    targets=actor.faceTargets
    def deltas(part,indices):
        return [{k:source.a(i).astype(float) for k,i in source.prim(6,part)['targets'][ind].items() if k in ('POSITION','NORMAL')} for ind in indices]
    dt=deltas(0,targets)
    if subdivide:t=subdivide_skin(a,t,dt)
    ys=a['POSITION'][:,1]
    fraction=smooth(1.475,1.55,ys)
    a.update(actor.rig({0:fraction,1:1-fraction}))
    cheek=e.primitive(a,t,skin,dt)
    actor.morph_mesh('Mara | Face',[cheek],targets)
    # Inner surfaces stay well behind the lips. Only the front part can be
    # revealed by the restrained breathing and speaking controls of this clip.
    b,tri=source.data_for(6,1)
    sub=[0,10,12,23]
    b,tri,used=crop_mesh(b,tri,b['POSITION'][tri,2].max(1)>.047)
    b.update(actor.bind(0,len(b['POSITION'])))
    actor.morph_mesh('Mara | Oral cavity',[e.primitive(b,tri,mouth,[{k:v[used] for k,v in d.items()} for d in deltas(1,sub)])],sub)
    face=Front(a['POSITION'],t,.025)
    actor.attachment_face=face
    def sample_weights(xy):
        idx,w,good=face.project(xy)
        # Obtain a continuous skin location even at the open lid boundary.
        w=np.maximum(w,0);w/=w.sum(1,keepdims=True)
        return idx,w
    def attach(xy,keys):
        idx,w=sample_weights(xy)
        lookup=lambda src:np.einsum('nki,nk->ni',src[idx],w)
        return lookup(a['POSITION']),unit(lookup(a['NORMAL'])),{k:lookup(dt[targets.index(k)]['POSITION']) for k in keys}
    make_eyes(actor,attach)
    make_brows(actor,attach)
    make_lashes(actor,attach)

def make_eyes(actor,attach):
    e=actor.e;h=actor.head
    lens=e.material('Cornea • sea glass',(1,.998,.991),.144,base=out/'Sea-iris.png',kind='eye')
    # 6.15 mm limbus on the model’s 30 mm frontal UV chart. Only the
    # two eyeballs use the curved optical interface, never the waterline.
    e.g['materials'][lens]['extras']['meridianIrisRadius']=.205
    water=e.material('Waterline',(.083,.026,.022),.207,kind='eye')
    caruncle=e.material('Caruncle',(.09,.03,.024),.29,kind='skin')
    primitives=[]
    for m in (0,1):
        center=actor.P[52+m]
        # Single lens from sclera to pupil avoids the discontinuity between
        # an alpha-cut sclera and a separate disc when the camera moves.
        # A center fan and a half-density inner ring keep the pupil closed.
        # The former 2 µm ring had edges a single float step apart in a pose.
        rows,cols=31,81
        angles=np.linspace(0,2*pi,cols)
        bands=np.linspace(.00015,pi*.62,rows+1)[1:]
        inner=angles[::2]
        theta=np.r_[0,inner,np.tile(angles,rows)]
        phi=np.r_[0,np.full(len(inner),bands[0]*.5),np.repeat(bands,cols)]
        start=1+len(inner)
        cap_faces=[]
        for i in range(len(inner)-1):
            a,b=1+i,2+i
            u=start+2*i
            cap_faces.extend([(0,a,b),(a,u,u+1),(a,u+1,b),(b,u+1,u+2)])
        tri=np.vstack((cap_faces,indices_grid(rows,cols,flip=True)+start))
        x=.01466*np.sin(phi)*np.cos(theta)
        y=.01462*np.sin(phi)*np.sin(theta)
        z=.01549*np.cos(phi)
        v=np.stack((x,y,z),axis=-1).reshape(-1,3)
        radius=norm(v[:,:2]);s=smooth(.0076,.0048,radius)
        v[:,2]+=.00024*s*(1-(radius/.008)**2)
        sphere=unit(v/np.square([.01466,.01462,.01549]))
        cap=v.copy();cap[:,2]=np.sqrt(np.maximum(1e-8,.0094**2-radius**2))
        n=unit(mix(sphere,unit(cap),s[:,None]))
        uv=v[:,:2]*np.array([1,-1])/.03+.5
        if m==1:uv[:,0]=1-uv[:,0]
        attrs={'POSITION':v+center,'NORMAL':n,'TEXCOORD_0':uv,**actor.bind(52+m,len(v))}
        primitives.append(e.primitive(attrs,tri,lens))
    e.mesh('Mara | Eyes',primitives,0)
    for m,mat,label in [(4,water,'Lid moisture'),(5,caruncle,'Tear ducts')]:
        attrs,tri=h.data_for(m)
        p=attrs['POSITION'];xy=p[:,:2].copy()
        onTop=(xy[:,1]>1.6327)&(np.abs(xy[:,0])>.023)
        xy[:,1]+=np.where(onTop,.00064,-.00064)
        keys=[17,20]
        _,_,offset=attach(xy,keys)
        attrs.update(actor.bind(0,len(p)))
        actor.morph_mesh('Mara | '+label,[e.primitive(attrs,tri,mat,[{'POSITION':offset[k]} for k in keys])],keys)

def fiber_ribbons(actor,p,n,thickness,colors,delta,mat):
    """Surface-aligned tapered ribbons, width and offsets are per fiber sample."""
    count,steps=p.shape[:2]
    ax=np.gradient(p,axis=1)
    side=unit(np.cross(ax,n))
    pair=np.stack((p-side*thickness[:,:,None]*.5,p+side*thickness[:,:,None]*.5),axis=2)
    points=pair.reshape(-1,3)
    normal=np.repeat(n.reshape(-1,3),2,axis=0)
    cell=indices_grid(steps,2);tri=(cell[None]+np.arange(count)[:,None,None]*steps*2).reshape(-1,3)
    uv=np.stack(np.meshgrid([0.,1.],np.linspace(1,0,steps)),axis=-1).reshape(-1,2)
    attrs={'POSITION':points,'NORMAL':normal,'TEXCOORD_0':np.tile(uv,(count,1)),**actor.bind(0,len(points))}
    targets=[{'POSITION':np.repeat(d.reshape(-1,3),2,axis=0)} for k,d in delta.items()]
    result=[]
    for j,m in enumerate(mat):
        active=colors==j
        if not active.any():continue
        selected,faces,used=crop_mesh(attrs,tri,np.repeat(active,len(cell)))
        result.append(actor.e.primitive(selected,faces,m,[{'POSITION':t['POSITION'][used]} for t in targets]))
    return result

def make_brows(actor,attach):
    e=actor.e
    materials=[e.material('Brow • '+t,c,r,kind='hair') for t,c,r in [('chestnut',(.025,.01,.005),.82),('sienna',(.051,.022,.012),.8),('fawn',(.08,.036,.022),.77)]]
    rng=np.random.default_rng(3046);samples=6
    pieces=[];keys=[10,13,14,15,16,17,20]
    for sign in [-1,1]:
        # Upright, wispy medial roots transition into overlapping lateral fans.
        count=743
        a=rng.beta(1.31,1.59,(count,1))
        t=np.linspace(0,1,samples)[None,:]
        along=2+smooth(.015,.37,a)*4.1
        dist=along*rng.uniform(.67,1.23,(count,1))
        width=2.57*(1-.65*a**2)*smooth(-.085,.09,a)
        level=np.clip(rng.normal(0,.61,(count,1)),-1.4,1.4)
        x=12.1+a*43.6 + rng.normal(0,.29,(count,1)) + t*dist
        arch=signals_brow(x)
        current=level*width*(1-.24*t)-.48
        current+=(1-smooth(.05,.50,a))*(t*3.96-1.32)
        current+=rng.normal(.16,.956,(count,1))*t+np.sin(t*pi)*rng.uniform(.18,.94,(count,1))
        y=arch+current+.27*sign-.33*sign*np.sin(x*.18)
        xy=np.stack((x*sign,y),axis=2)*.001
        base,normal,delta=attach(xy.reshape(-1,2),keys)
        normal=normal.reshape(count,samples,3)
        lift=(.116+.171*t+np.sin(t*pi)*rng.uniform(.137,.301,(count,1)))*.001
        p=base.reshape(count,samples,3)+normal*lift[:,:,None]
        thick=rng.uniform(.097,.181,(count,1))*(1-.87*t**1.8)*(.92+.33*np.sin(t*pi))*.001
        colors=rng.choice(len(materials),count,p=[.56,.35,.09])
        pieces+=fiber_ribbons(actor,p,normal,thick,colors,delta,materials)
    actor.morph_mesh('Mara | Brow fibers',pieces,keys)

def signals_brow(x):
    return PchipInterpolator([10,15,22,30,38,43,47,51,56,62,68],
                             [1648.8,1649,1650.3,1652.6,1654.6,1655.25,1654.78,1653.42,1650.6,1646.6,1642.3])(x)

def make_lashes(actor,attach):
    e=actor.e;keys=[17,20,13,14,15,16]
    materials=[e.material('Lash • umber',(.012,.0056,.0036),.68,kind='hair'),e.material('Lash • tips',(.046,.018,.0095),.7,kind='hair')]
    rng=np.random.default_rng(345)
    points=[22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47]
    upper=PchipInterpolator(points,[1633.2,1633.82,1634.92,1635.86,1636.49,1637.12,1637.43,1637.75,1637.90,1638.06,1638.10,1638.22,1638.22,1638.08,1638.04,1637.92,1637.75,1637.59,1637.31,1636.96,1636.49,1636.02,1635.24,1634.45,1633.67,1632.53])
    lower=PchipInterpolator(points,[1631.65,1631.31,1631,1630.69,1630.22,1629.75,1629.27,1628.8,1628.49,1628.18,1627.86,1627.71,1627.71,1627.55,1627.55,1627.55,1627.86,1628.02,1628.18,1628.49,1628.8,1629.27,1629.75,1630.37,1631.16,1631.98])
    pieces=[]
    for sign in [-1,1]:
        for top in [True,False]:
            d=1 if top else -1;count=124 if top else 74
            a=np.sort(rng.uniform(0,1,count))[:,None]
            x=23.3+a*23.25;y=(upper if top else lower)(x)+d*rng.uniform(.095,.65,(count,1))
            xy=np.column_stack((x*sign,y))*.001
            root,n,delta=attach(xy,keys)
            length=(.39+.67*np.sin(a*pi*.88))*rng.uniform(.74,1.12,(count,1))
            length*=6.4 if top else 3.7
            t=np.linspace(0,1,6)[None,:]
            fan=(a-.206)*.79 + rng.normal(.04,.136,(count,1))
            curl=rng.uniform(.82,1.22,(count,1))
            shape=np.stack((sign*fan*t,d*curl*t*(-.12+.7*t),(.87-.18*t)*t*np.ones_like(fan)),axis=2)*length[:,:,None]*.001
            p=root[:,None]+n[:,None]*.0001+shape
            normal=unit(np.repeat(n[:,None],6,axis=1)+v3(0,-.61*d,.23))
            blink=delta[17].copy()
            for k in delta:delta[k]=np.repeat(delta[k][:,None],6,axis=1)
            if top:
                delta[17][:,:,1]-=.001*length*t**1.34*1.05
                delta[17][:,:,2]-=.001*length*t**1.3*.18
            thick=rng.uniform(.129,.213,(count,1))*(1-.95*t**1.7)*(1 if top else .68)*.001
            colors=rng.choice(2,count,p=[.88,.12] if top else [.46,.54])
            pieces+=fiber_ribbons(actor,p,normal,thick,colors,delta,materials)
    actor.morph_mesh('Mara | Lashes',pieces,keys)
