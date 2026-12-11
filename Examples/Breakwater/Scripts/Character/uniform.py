from tailoring import *
from hardware import boxes

def uniform(actor):
    T=Tailor(actor);e=actor.e;m=fabric_set(actor)
    mitt=actor.fabric('Hide','Gloves | black oiled kid','standard',(.39,.491,.625),.97)
    trouser=actor.fabric('Drill','Trousers | navy drill','fabric',(.044,.115,.856),1)
    # Oiled work boots keep the grain of the gloves, with a duller waxed finish.
    boot=e.material('Boots | waxed hide',color=(.32,.415,.52),rough=.774,
                    base=out/'Hide-color.png',normal=out/'Hide-normal.png',kind='standard')
    e.g['materials'][boot]['occlusionTexture']=e.texture(out/'Hide-orm.png')
    m['boot']=boot;m['mitt']=mitt
    # The embedded hand rig drives each glove finger. A small physical offset
    # and restrained smoothing give the leather some loft around the knuckles.
    a,tri=actor.body.data_for(0)
    p=a['POSITION']
    k=(np.abs(p[tri,0]).min(1)>.425)
    a,tri,_=crop_mesh(a,tri,k)
    p=a['POSITION'];n=a['NORMAL'];uv=a['TEXCOORD_0']
    p=p+.00153*n
    T.add(mitt,p,tri,uv*6.4,{k:a[k] for k in ('JOINTS_0','WEIGHTS_0')},n)
    # Layer a supple extended cuff under each sleeve.
    P=Tailor(actor,True)
    for s in (1,-1):
        j=17 if s==1 else 36
        wrist=P.P[j];arm=P.P[j+1]
        a,y=axisSamples(27,53,(-pi,pi),(wrist[1]-.058,wrist[1]+.045))
        def gauntlet(a,y,r=0):
            a,y=np.broadcast_arrays(a,y)
            t=y-wrist[1];h=smooth(-.011,-.064,t)
            rad=.034+.0099*(t+.065)/.11+.002*np.sin(a*3+t*184)+.0014*np.sin(a*7-t*57)+r
            # Turn the cut edge back inside the palm, underneath the leather
            # wrist binding. Both surfaces follow the same rigid hand frame.
            tuck=smooth(-.037,-.058,t)
            rx=mix(rad-.007*h,.0114,tuck)
            rz=mix(rad+.012*h,.0248,tuck)
            return stack(wrist[0]+s*rx*np.sin(a)-t*.049*s-.004*s*tuck,
                         y,wrist[2]+rz*np.cos(a)-t*.39)
        P.grid(mitt,gauntlet(a,y),uv2(a*.21,y*5),j,s<0)
        a=np.linspace(-pi,pi,48)
        P.pipe(m['rubber'],gauntlet(a,wrist[1]-.032,.001),.00257,j)
        P.pipe(m['seam'],gauntlet(a,wrist[1]-.038,.001),.00079,j)
        p=gauntlet(.78,wrist[1]-.033,.001)
        P.snap(m['brass'],m['rubber'],p,v3(.68*s,0,.71),.0048,j)
    P.complete('Mara | Gauntlets')
    # Fine form follows the original tailored leg mesh. Add compression,
    # gathered fabric over the boot and a slight twist in each knee.
    pants,f=actor.body.data_for(1)
    p=pants['POSITION'];n=pants['NORMAL'];x,y,z=p.T;s=np.sign(x)
    # A wide, C1 roll-off prevents a hard pinch in the trousers on deep knee flexion.
    joints=pants['JOINTS_0'];weights=pants['WEIGHTS_0']
    for upper in (44,48):
        selected=(y>.3393)&(y<.6793)&np.isin(joints[:,0],[upper,upper+1])
        v=.5+(.5093-y[selected])/.34
        w=v*v*(3-2*v)
        joints[selected]=np.column_stack([np.where(w<=.5,upper,upper+1),np.where(w<=.5,upper+1,upper),np.zeros((len(w),2))])
        weights[selected]=np.column_stack([np.maximum(w,1-w),np.minimum(w,1-w),np.zeros((len(w),2))])
    xc=.149-.07*y;zc=-.07+.039*y;ang=np.arctan2((np.abs(x)-xc)*1.05,z-zc)
    a=ang
    mask=smooth(.20,.253,y)*smooth(.885,.75,y)
    d=.0034*np.cos(5*a+5.18*y)+.0017*np.sin(10*a-11*y+np.sin(8*a))
    d+=.0061*ridge(y,.293+np.sin(2*a+.61*s)*.024,.019)
    d+=.0088*ridge(y,.242+.029*np.cos(a+.39*s),.014)
    d-=.0045*ridge(y,.379+.034*np.cos(2*a+.42*s),.022)
    d+=.0094*ridge(y,.456+.035*np.sin(a-.65*s),.016)*(.72+.31*np.cos(a))
    d-=.008*ridge(y,.531-.031*np.sin(a+.45*s),.021)*(.76+.24*np.sin(a))
    d+=.0052*ridge(y,.574+.044*np.cos(a+.21*s),.018)
    d-=.0064*ridge(y,.677+.063*np.sin(a+.69*s),.018)
    p=p+n*(.0024+.64*d*mask)[:,None]
    T.add(trouser,p,f,pants['TEXCOORD_0']*8,{k:pants[k] for k in ('JOINTS_0','WEIGHTS_0')})
    for sign in [1,-1]:
        boots(T,m,sign)
    T.complete('Mara | Work trousers and sea boots')

bootSections=curve([
    [.0,.058,.151,-.118,.001],[.017,.059,.153,-.117,.002],
    [.028,.062,.155,-.115,.0015],[.042,.063,.156,-.114,.001],
    [.055,.061,.151,-.112,0],[.071,.058,.136,-.112,.001],
    [.08,.057,.108,-.109,.001],[.085,.056,.076,-.108,.002],
    [.096,.054,.052,-.109,.002],[.119,.051,.025,-.113,.0],
    [.144,.052,.008,-.126,-.003],[.171,.056,.003,-.135,-.006],
    [.21,.06,.009,-.139,-.009],[.24,.064,.013,-.144,-.011],[.258,.063,.012,-.144,-.012]])
def last(s,a,y,r=0):
    a,y=np.broadcast_arrays(a,y)
    width,front,back,center=np.moveaxis(bootSections(y),-1,0)
    co=np.cos(a);u=np.sin(a)
    # Leather flexes at the instep and gathers above the counter.
    h=.0014*ridge(y,.133+.015*co+.004*s*u,.012)*(.3+.7*co**2)
    h-=.0016*ridge(y,.178-.022*co+.006*s*u,.015)*(.7-.3*co)
    # A narrower instep, asymmetric toe box and flared welt.
    x=s*(.147+center+(width+r+h)*signedpow(u,.747)*(1-.176*gauss(co,-.386,.36)*smooth(.149,.068,y)))
    z=(back+front)*.5+((front-back)*.5+h+r)*signedpow(co,.769)
    return stack(x,y+.0068*co**5*smooth(.071,0,y)*np.maximum(co,0),z)
def boots(T,m,sign):
    s=sign;foot=44 if s>0 else 48;rig=leg(s);rub=m['rubber'];leather=m['boot']
    a,y=axisSamples(37,57,(-pi,pi),(.028,.251))
    T.grid(leather,last(s,a,y),uv2(a*.275,(.3-y)*3.7),rig,s<0)
    for low,high,rad,mat in [(.004,.023,.0029,rub),(.021,.032,.0037,m['stitch']),(.03,.039,.0032,rub),(.217,.252,.004,leather),(.204,.217,.003,rub)]:
        a,y=axisSamples(5,57,(-pi,pi),(low,high))
        T.grid(mat,last(s,a,y,rad),uv2(a*.26,(.254-y)*3.67),rig,s<0)
    a=np.linspace(-pi,pi,64)
    for y,r,mat in [(.007,.00262,rub),(.031,.00361,rub),(.038,.00182,rub),(.042,.00094,m['seam']),(.218,.00164,m['stitch']),(.251,.0067,rub)]:
        T.pipe(mat,last(s,a,y,.0015),r,rig)
    # Layered outsoles with tread blocks and a recessed heel gap.
    for y in [.004,.021]:
        a,r=axisSamples(3,57,(-pi,pi),(.01,1))
        q=last(s,a,y,.0029);mid=v3(.147*s,y,.012)
        T.grid(rub,mid+(q-mid)*r[...,None],uv2(a*.42,r),foot,s<0)
    z=np.arange(-.103,.14,.016)
    z=z[(z<-.046)|(z>-.019)]
    widths=.055-.014*smooth(.078,.142,z)-.01*smooth(-.078,-.109,z)
    for band in [-1,1]:
        cent=stack(.147*s+band*widths*.49,.005+.0063*smooth(.078,.148,z),z)
        boxes(T,rub,cent,stack(widths*.49,0,.007*band),np.broadcast_to([0,.005,0],cent.shape),np.broadcast_to([0,0,.0048],cent.shape),foot)
    def vamp(a,t,dr=.00168):
        y=.081+.144*t-.012*(a/.74)**2+.007*np.sin(t*2*pi)
        return last(s,a,y,dr)
    a,v=axisSamples(30,13,(-.578,.578))
    T.grid(m['mitt'],vamp(a,v),uv2(a*.38,v*.56),rig,s<0)
    for flank in [-1,1]:
        t=np.linspace(0,1,42);T.pipe(m['stitch'],vamp(flank*.61,t,.002),.0025,rig)
    centers=[]
    for k,t in enumerate(np.linspace(.12,.91,6)):
        pair=[]
        for flank in [-1,1]:
            p=vamp(.438*flank,t,.003)
            n=N(v3(s*flank*.54,.42 if k<=2 else .09,.78))
            T.turn(m['brass'],p,n,[[.005,-.001],[.0055,.0003],[.0042,.0019],[.0026,.0017],[.0021,-.001]],rig,12)
            pair.append(p+n*.0026)
        centers.append(pair)
    for i in range(5):
        for j in (0,1):
            a=centers[i][j];b=centers[i+1][1-j]
            q=np.linspace(0,1,12)
            pts=mix(a,b,q[:,None])+stack(0,.002*np.sin(pi*q),(.013-.002*j)*np.sin(pi*q))
            T.pipe(m['stitch'],pts,.00161,rig,6)
    # Armored toe cap, stitched welt and heel pull tab.
    a,t=axisSamples(13,29,(-1.27,1.27))
    y=.036+t*(.048-.022*(a/1.27)**2)
    T.grid(rub,last(s,a,y,.0022),uv2(.5+a*.36,.6-t*.2),foot,s<0)
    T.stitches(m['thread'],last(s,a[-1],y[-1],.00286),v3(0,.65,.74),foot,.004,.00049)
    # A broad, stitched counter protects the heel from the raised deck lip.
    a,t=axisSamples(9,31,(-1.12,1.12))
    y=.038+t*(.045+.013*np.cos(2.8*a))
    T.grid(leather,last(s,pi+a,y,.0018),uv2(.52+a*.25,(.3-y)*3.7),rig,s<0)
    T.pipe(m['stitch'],last(s,pi+a[-1],y[-1],.0016),.00104,rig,5)
    # A lapped heel stay spreads the pull tab's load down to the welt.
    a,y=axisSamples(23,9,(-1,1),(.041,.247))
    angle=pi+a*(.112+.205*gauss(y,.052,.034)+.024*smooth(.164,.245,y))
    T.grid(leather,last(s,angle,y,.0023),uv2(.5+a*.048,(.3-y)*3.7),rig,s<0)
    for k in (0,-1):
        T.pipe(m['stitch'],last(s,angle[:,k],y[:,k],.0023),.00093,rig,5)
    t=np.linspace(0,pi,18)
    T.pipe(leather,stack(s*.135+.011*np.cos(t),.241+.029*np.sin(t),-.142-.011*np.sin(t)),.006,rig,7,flatten=.56)
