from tailoring import *

def outward(p):
    return N((p-v3(0,0,-.045))*[.81,0,1.15])
def collar_n(p):
    return N((p-v3(0,0,-.047))*[1,0,1.17])
def teeth(T,m,path,axis,rig,pitch=.00395,width=.0017):
    # Interlocked individual zip teeth, backed by a dark twill tape.
    samples=interp_path(path,pitch);loc=samples[1:-1]
    forward=N(np.gradient(samples,axis=0))[1:-1];f=axis(loc);right=N(np.cross(forward,f))
    flip=np.where(np.arange(len(loc))%2,1,-1)
    ctr=loc+f*.00095+right*flip[:,None]*(width*.39)
    x,y,z=right*width,forward*(pitch*.354),f*.00077
    boxes(T,m['brass'],ctr,x,y,z,rig)
def boxes(T,material,center,x,y,z,rig):
    # Batch repeated small pieces to avoid an entity or draw per tooth.
    unitBoxes=[]
    ids=[]
    for axis in range(3):
        for s in (-1,1):
            a=[x,y,z];one=a[axis]*s;two=a[(axis+1)%3];three=a[(axis+2)%3]
            v=center+one
            tri=indices_grid(2,2,flip=s<0)
            unitBoxes.extend([v-two-three,v+two-three,v-two+three,v+two+three])
            ids.extend(tri+len(unitBoxes)-4)
    data=np.stack(unitBoxes,axis=1)
    uv=np.tile(np.array([[0.,0.],[1.,0.],[0.,1.],[1.,1.]]),(len(data)*6,1))
    faces=(vec(ids)[None]+np.arange(len(center))[:,None,None]*len(unitBoxes)).reshape(-1,3)
    p=data.reshape(-1,3);faces=faces.astype(int)
    T.add(material,p,faces,uv,rig,compute_normals(p,faces,merge=False))
def front_panel(T,m):
    a,y=axisSamples(92,13,(-.066,.066),(.827,1.299))
    T.grid(m['rubber'],coat_shell(a,y,.0029),uv2(a*1.3,y*2.5),torso)
    for sign in [1,-1]:
        a,y=axisSamples(88,9,(.057,.144 if sign<0 else .187),(.83,1.298))
        f=coat_shell(a*sign,y,.0026+.0017*np.cos((a-.057)*17))
        T.grid(m['fold'] if sign>0 else m['shell'],f,uv2(sign*a,y*-5),torso,sign<0)
        line=np.linspace(.826,1.295,98)
        T.pipe(m['seam'],coat_shell(.058*sign,line,.0034),.0016,torso)
        T.stitches(m['thread'],coat_shell(.078*sign,line,.00445),outward,torso,.0044,.0007)
        T.stitches(m['seam'],coat_shell((.171 if sign>0 else .122)*sign,line,.0037),outward,torso,.004,.00073)
    y=np.linspace(.828,1.299,115)
    line=coat_shell(0,y,.00396)
    T.pipe(m['stitch'],line,.00268,torso)
    teeth(T,m,line+v3(0,0,.0023),outward,torso,.00365,.0023)
    for y in [.868,.964,1.062,1.157,1.245]:
        a=.122+.006*cos(y*47);point=coat_shell(a,y,.005)
        T.snap(m['brass'],m['rubber'],point,outward(point),.00715,torso)
    # Large cast slider, bent pull tab and a knotted leather extension.
    top=coat_shell(0,1.292,.009)
    T.pad(m['brass'],top,v3(.0066,0,0),v3(0,.009,0),v3(0,0,.002),torso)
    T.pad(m['rubber'],top+v3(0,0,.003),v3(.0033,0,0),v3(0,.0055,0),v3(0,0,.0014),torso)
    t=np.linspace(0,2*pi,33)
    loop=top+stack(np.sin(t)*.005+.0033,.011*np.cos(t)-.009,.0049-.0039*np.cos(t))
    T.pipe(m['brass'],loop,.0016,torso,7)
    bit=top+np.array([[.003,-.018,.009],[.007,-.021,.009],[.012,-.026,.009],[.017,-.041,.009],[.026,-.069,.008]])
    T.pipe(m['leather'],interp_path(bit,.004),.0042,torso,8,repeat=.06,axis=[0,0,1],flatten=.39)
    T.turn(m['brass'],bit[-1],N(bit[-1]-bit[-2]),[[.0046,-.004],[.0046,.002],[.0039,.003],[.0005,.003]],torso,14)

def collar_trim(T,m):
    for sign in [-1,1]:
        ts=np.linspace(0,1,78)
        edge=collar_shell(.0002*sign,ts,.0018)
        teeth(T,m,edge,collar_n,neck,pitch=.0041,width=.00204)
        a=np.linspace(.0001,pi/2-hole(0),54)
        T.pipe(m['seam'],collar_shell(a*sign,0,.00137),.00131,neck)
        T.stitches(m['thread'],collar_shell(a*sign,.024,.00144),collar_n,neck,.00384,.00058)
        a=np.linspace(.0001,pi,103)
        T.stitches(m['thread'],collar_shell(a*sign,.968,.0016),collar_n,neck,.0039,.00062)
        # Sturm flap eyelets, threaded shock cord and a spring-loaded stop.
        az=.248*sign;t=.809-.024*sign;center=collar_shell(az,t,.002)
        n=collar_n(center)
        T.turn(m['brass'],center,n,[[.0085,-.0018],[.0087,.0007],[.0076,.0019],[.0051,.0019],[.0038,.0009],[.0036,-.003]],neck)
        T.turn(m['rubber'],center,n,[[.0045,-.002],[.0043,.0006],[.0001,.0008]],neck)
        ds=np.linspace(0,1,27)
        taper=.46+.083*sign
        line=collar_shell(az+sign*.069*np.sin(ds*pi),t-ds*taper,.0024+.009*np.sin(ds*pi)+.011*ds)
        line[0]=center
        T.pipe(m['rubber'],line,.00224,neck,7)
        stop=line[-1];a=N(line[-1]-line[-3]);b=N(np.cross(a,collar_n(stop)));c=N(np.cross(b,a))
        T.turn(m['rubber'],stop,b,[[.004,-.009],[.008,-.0068],[.009,-.003],[.009,.006],[.007,.008],[.003,.009]],neck,16)
        T.turn(m['brass'],stop+b*.009,b,[[.0042,0],[.0044,.0031],[.0037,.004],[.0001,.004]],neck,14)
        t2=np.linspace(0,1,19)
        loose=stop+stack(sign*.003*np.sin(t2*pi)-.005*sign*t2,-t2*(.032+.006*sign),.019*t2+.003*np.sin(t2*pi))
        T.pipe(m['rubber'],loose,.00211,neck,6)
        T.turn(m['brass'],loose[-1],N(loose[-1]-loose[-2]),[[.0031,-.009],[.0032,.001],[.002,.002],[.0005,.002]],neck,14)
        flag=collar_shell(.142*sign,.197,.0026)
        T.snap(m['brass'],m['rubber'],flag,collar_n(flag),.0067,neck)

def chest_pocket(T,m,sign):
    def shape(u,v,relief):
        a=(.281+.628*u+.009*np.sin(pi*v)+.045*(1-v))*sign
        y=1.116+.158*v+.007*(u-.5)-.014*np.sin(pi*u)*smooth(.25,0,v)
        fold=.00161*np.sin(u*9+v*3.2)+.0017*np.sin(u*17-2.2*v)
        return coat_shell(a,y,relief+(.006+fold)*bath(u)**.5*bath(v)**.4)
    u,v=axisSamples(26,26)
    T.grid(m['fold'],shape(u,v,.0027),uv2(u*.67,v*-.74),torso,sign<0)
    line=np.linspace(0,1,36)
    for u in [0,1]:
        T.pipe(m['seam'],shape(u,line,.0026),.00172,torso)
        T.stitches(m['thread'],shape(.044+.91*u,line,.00385),outward,torso,.004,.00059)
    T.pipe(m['seam'],shape(line,0,.00265),.00162,torso)
    T.stitches(m['thread'],shape(line,.044,.0038),outward,torso,.004,.00061)
    u,v=axisSamples(10,28)
    def flap(u,v,lift=0):
        return shape(u,.752+.248*v-.091*np.sin(u*pi)*(1-v),.009+.003*np.sin(u*pi)+lift)
    T.grid(m['shell'],flap(u,v),uv2(u*.68,-v*.225),torso,sign<0)
    T.pipe(m['seam'],flap(line,0),.00205,torso)
    T.stitches(m['thread'],flap(line,.155,.00078),outward,torso,.0037,.00069)
    T.stitches(m['stitch'],flap(line,.89,.00065),outward,torso,.0041,.00067)
    button=flap(.5,.298,.0022)
    T.snap(m['brass'],m['rubber'],button,outward(button),.0076,torso)

def slit(T,m,sign):
    def shape(u,v,lift=0):
        a=(.38+.515*v+.116*u+.031*np.sin(v*pi))*sign
        return coat_shell(a,1.071-.168*v+.009*u,.0033+.0021*np.sin(u*pi)+lift)
    u,v=axisSamples(46,8)
    line=np.linspace(0,1,42)
    T.grid(m['rubber'],shape(u,v),uv2(u*.108,v*.74),torso,sign>0)
    T.pipe(m['stitch'],shape(.497,line,.0008),.0026,torso)
    teeth(T,m,shape(.5,line,.0025),outward,torso,.0043,.00186)
    for u in [.02,.98]:
        T.pipe(m['fold'],shape(u,line,.0018),.0028,torso)
        T.stitches(m['thread'],shape(u,line,.0048),outward,torso,.0048,.00071)
    T.snap(m['brass'],m['rubber'],shape(.5,.035,.0044),outward(shape(.5,.05)),.0053,torso)

def sleeve_trim(T,m,sign):
    j=19 if sign==1 else 38
    shoulder,arm,wrist=T.P[j],T.P[j-1],T.P[j-2]
    c=sleeve_profile(sign,shoulder,arm,wrist)
    rig=sleeve(sign)
    def shape(a,y,r):return sleeve_shell(c,sign,a,y,r)
    def normals(p):
        center=c(p[:,1])
        return N(stack(p[:,0]-sign*center[:,0],0,p[:,2]-center[:,1]))
    # Return the inner facing to the glove so a lifted arm has a finished cuff.
    a,v=axisSamples(6,57,(-pi,pi))
    lip=shape(a,wrist[1]-.012,.002)
    snug=wrist+stack(sign*.031*np.sin(a),-.007,.034*np.cos(a))
    T.grid(m['lining'],mix(lip,snug,v[...,None]),uv2(a*.24,v*.094),rig,sign>0)
    # Reinforced cuff with an overlapping leather wrist tab.
    a,y=axisSamples(9,65,(-pi,pi),(wrist[1]-.009,wrist[1]+.019))
    T.grid(m['lining'],shape(a,y,.0045),uv2(a*.246,y*4.7),rig,sign<0)
    a=np.linspace(-pi,pi,68)
    for y in [wrist[1]-.006,wrist[1]+.016]:
        T.stitches(m['thread'],shape(a,y,.0053),normals,rig,.00424,.00064)
    a,y=axisSamples(5,20,(-.37,1.3),(wrist[1]-.007,wrist[1]+.017))
    T.grid(m['leather'],shape(a,y,.0065),uv2(a*.32,y*4),rig,sign<0)
    p=shape(-.074,wrist[1]+.004,.008)
    T.snap(m['brass'],m['rubber'],p,normals(p[None])[0],.00745,rig)
    # Bind the retroreflective patch up to the edge of the sleeve's
    # softer gusset. Run the short end seams into the inner arm.
    for y0,y1,mat in [(1.233,1.274,'lining'),(1.24,1.263,'tape'),(1.268,1.27,'tape')]:
        border=.054 if mat=='tape' else 0
        a,v=axisSamples(8,56,(-.342+border,pi+.395-border))
        y=y0+(y1-y0)*v+.0117*np.sin(a)+.0062*np.cos(a+.73)
        T.grid(m[mat],shape(a,y,.0022 if mat=='lining' else .0035),uv2(a*.358,(1.5-y)*5),rig,sign<0)
    for d in (1.235,1.271):
        a=np.linspace(-.323,pi+.371,58)
        T.stitches(m['stitch'],shape(a,d+.0117*np.sin(a)+.0062*np.cos(a+.73),.0039),normals,rig,.0043,.00058)
    for a in (-.323,pi+.371):
        y=np.linspace(1.235,1.272,9)+.0117*np.sin(a)+.0062*np.cos(a+.73)
        T.stitches(m['stitch'],shape(a,y,.00265),normals,rig,.00317,.00063)
    y=np.linspace(wrist[1]+.045,1.234,82)
    a=1.711+.289*np.sin(7*y+.105*sign)
    T.pipe(m['seam'],shape(a,y,.00086),.00143,rig)
    T.stitches(m['thread'],shape(a-.066,y,.0013),normals,rig,.0045,.00069)
def back_panel(T,m):
    # A lapped centre seam and a stitched drawcord casing. Keep both on
    # the same skinned panel so the simulated hem carries the thread.
    a,y=axisSamples(84,5,(pi-.041,pi+.007),(.842,1.342))
    lap=coat_shell(a,y,.0011+.00065*bath((a-pi+.041)/.048))
    T.grid(m['fold'],lap,uv2(a*.756,(1.51-y)*4.86),torso)
    y=np.linspace(.844,1.342,86)
    T.stitches(m['thread'],coat_shell(pi-.026,y,.00195),outward,torso,.0045,.00068)
    a,t=axisSamples(7,81,(pi/2,3*pi/2),(-1,1))
    a=np.arctan2(np.sin(a),np.cos(a))
    level=waist(a)+.0108*t
    casing=coat_shell(a,level,.00189+.00114*(1-t*t))
    T.grid(m['fold'],casing,uv2(np.unwrap(a,axis=1)*.756,(1.51-level)*4.86),torso)
    a=np.linspace(pi/2,3*pi/2,101)
    a=np.arctan2(np.sin(a),np.cos(a))
    for d in [-.0077,.0077]:
        T.stitches(m['thread'],coat_shell(a,waist(a)+d,.00276),outward,torso,.00446,.00073)
    # The rear edge of the yoke runs from one raglan seam to the other.
    limit=pi/2-hole(0)
    a=np.linspace(pi-limit,pi+limit,73)
    edge=collar_shell(a,0,.00036)
    T.pipe(m['fold'],edge,.00154,torso,6)
    T.stitches(m['thread'],collar_shell(a,.036,.00095),outward,torso,.00425,.00061)

def trim(T,m):
    front_panel(T,m)
    collar_trim(T,m)
    back_panel(T,m)
    chest_pocket(T,m,-1)
    for s in (-1,1):
        slit(T,m,s)
        sleeve_trim(T,m,s)
