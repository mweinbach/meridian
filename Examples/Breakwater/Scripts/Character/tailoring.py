from atelier import *

# Horizontal sections specify the padded silhouette in the bind torso.
jacket=curve([(.785,.22,.111,-.207),(.83,.221,.11,-.207),(.87,.218,.108,-.204),
    (.931,.211,.106,-.198),(1.012,.199,.095,-.182),(1.064,.187,.088,-.178),
    (1.095,.179,.081,-.174),(1.13,.19,.089,-.181),(1.173,.184,.091,-.186),
    (1.213,.181,.096,-.191),(1.251,.181,.103,-.194),(1.302,.189,.098,-.19),
    (1.345,.193,.084,-.183),(1.383,.197,.064,-.18),(1.407,.199,.052,-.173),
    (1.44,.191,.035,-.163),(1.459,.171,.016,-.146),(1.478,.133,.002,-.139),
    (1.494,.089,-.015,-.124),(1.51,.06,-.036,-.108)])
def waist(a):
    # The back drawcord sags between the side seams.
    return 1.118+.017*(1+np.cos(a))+.0041*np.sin(2*a-.33)

def coat_shell(a,y,relief=0):
    a,y=np.broadcast_arrays(a,y);co=np.cos(a);si=np.sin(a)
    yy=y+.009*np.cos(a*2-.74)*smooth(.98,.83,y)+.006*si*smooth(1.35,1.495,y)
    width,front,back=np.moveaxis(jacket(y),-1,0);depth=(front-back)*.5;mid=(front+back)*.5
    f=yy-1.1
    # Tension originates at the pockets, belt line, and seams. Avoid
    # periodic angular waves over broad areas of canvas.
    folds=(.00192*np.sin(7*a+f*4+.64*np.sin(3*a+yy*8))+
           .00077*np.sin(13*a-yy*7+.65*np.sin(9*a+yy*8)))
    folds*=1-.73*smooth(1.228,1.383,y)
    folds+=.004*ridge(f,.013+.023*np.cos(4*a-.54),.016)*smooth(.14,1.04,abs(si))
    folds+=.0067*ridge(f,-.043+.044*si+.009*np.sin(5*a),.021)*(.45+.55*abs(si))
    folds+=.004*ridge(f,.051-.034*np.sin(3*a),.016)*smooth(.25,.65,abs(si))
    folds-=.0031*ridge(f,.093-.07*si,.019)*smooth(.3,.76,abs(si))
    for sign,scale in [(1,1),(-1,.84)]:
        t=sign*a
        folds-=.0033*gauss(t,.72+(y-1.32)*1.97,.101)*gauss(y,1.28,.091)
        folds+=.00465*ridge(y,1.249+.096*(t-.76)+sign*.02,.017)*gauss(t,1.18,.402)*scale
        folds-=.005*gauss(t,.44+.44*(y-.83),.13)*gauss(y,.94,.108)*scale
        folds+=.004*gauss(t,1.1+sign*.37*(y-.89),.15)*gauss(y,.884,.143)
    folds*=.36+.64*smooth(.014,.35,abs(si))
    # Ease between the waistband and the shoulder blades. The centre seam
    # pulls the back taut, with slack gathering under the armholes instead.
    u=np.arctan2(si,-co)
    back_panel=smooth(-.04,-.67,co)
    d=y-waist(a)
    seam=gauss(u,0,.045)
    ease=-.0028*gauss(d,0,.014)+.0017*ridge(d,.025+.012*u,.014)
    ease+=.0034*gauss(u,.595+.49*d,.079)*gauss(d,-.105,.126)
    ease-=.0036*gauss(u,.48+.62*d,.068)*gauss(d,-.098,.139)
    ease+=.0039*gauss(u,-.63+.91*d,.126)*gauss(d,-.128,.153)
    ease-=.0039*gauss(u,-.48+.79*d,.083)*gauss(d,-.112,.129)
    for s in (-1,1):
        side=s*u
        ease-=.0043*gauss(d,.044+.138*side+s*.013,.013)*gauss(side,.688,.293)
        ease+=.0032*gauss(d,.025+.159*side+s*.013,.015)*gauss(side,.604,.303)
        ease-=.0026*gauss(side,.29+.86*d+s*.05,.055)*gauss(d,.093,.127)
    folds=mix(folds,folds*.43+ease+.00092*seam,back_panel)
    folds+=relief
    x=(width+folds)*signedpow(si,.887)
    z=mid+(depth+folds)*signedpow(co,.845)
    z-=.0065*gauss(y,1.253,.113)*gauss(a,0,.26)
    return stack(x,yy,z)

def sleeve_profile(sign,shoulder,arm,wrist):
    sy,ay,wy=shoulder[1],arm[1],wrist[1]
    x0,x1,x2=np.abs([shoulder[0],arm[0],wrist[0]]);z0,z1,z2=shoulder[2],arm[2],wrist[2]
    return curve([(wy-.036,x2+.005,z2+.018,.044,.046),(wy-.012,x2+.004,z2+.008,.049,.053),
                  (wy+.034,x2,z2-.008,.053,.054),(wy+.047,x2-.002,z2-.013,.058,.062),
                  (wy+.065,x2-.004,z2-.018,.066,.069),(wy+.113,(x2+x1)*.5,(z1+z2)*.5,.063,.068),
                  (ay-.046,x1+.01,z1+.009,.068,.071),(ay,x1+.006,z1,.068,.076),
                  (ay+.046,x1-.005,z1-.003,.066,.075),(sy-.148,x1-.017,z0-.008,.067,.079),
                  (sy-.075,x0+.039,z0-.002,.075,.091),(sy-.009,x0+.025,z0+.001,.075,.086),
                  (sy+.026,x0+.012,z0-.002,.067,.077),(sy+.049,x0+.003,z0-.007,.053,.057),
                  (sy+.068,x0-.007,z0-.01,.034,.035),(sy+.076,x0-.016,z0-.012,.006,.007)])
def sleeve_shell(c,s,a,y,relief=0):
    a,y=np.broadcast_arrays(a,y);si=np.sin(a);co=np.cos(a)
    x,z,r,d=np.moveaxis(c(y),-1,0)
    t=y-1.166
    k=.25+.75*smooth(1.43,1.36,y)*smooth(.98,1.04,y)
    dr=.0026*np.cos(6*a+y*14+s)+.0016*np.sin(10*a-y*7+.7*np.sin(3*a+t*20))+.00095*np.sin(15*a+t*35)
    dr+=.0078*ridge(t,-.037+.018*si+.027*co,.013)+.008*ridge(t,.005-.019*si+.025*co,.014)
    dr+=.006*ridge(t,.043+.028*np.cos(a+1.3*s),.012)*(.4+.6*co)
    dr-=.0052*ridge(t,.08-.013*si+.038*co,.013)*(.33+.67*si)
    dr+=.0066*ridge(t,-.134-.018*si+.018*co,.015)
    dr-=.0056*ridge(t,-.089-.018*si-.016*np.cos(2*a),.014)*(.78-.22*co)
    dr+=.0037*ridge(t,.156+.038*np.cos(a-.73),.016)
    dr=dr*k*(.47-.19*smooth(1.166,1.314,y))+relief
    return stack(s*(x+(r+dr)*si),y+(si*.012+co*.012)*smooth(1.215,1.076,y),z+(d+dr)*co)

def scarf_shell(a,t,relief=0):
    a,t=np.broadcast_arrays(a,t);si=np.sin(a);co=np.cos(a)
    upper=1.53-.015*co+.009*si+.0052*np.sin(3*a+.4)-.008*np.cos(2*a+.41)
    lower=1.332-.008*co+.009*si+.0045*np.sin(3*a)
    yy=lower+(upper-lower)*t+.018*np.sin(2*t*pi+si*.78)*.31
    g=t+.16*np.sin(a-.25)+.088*np.sin(2*a+.31)*np.cos(pi*t)
    # Fold lips, overlapping bias-knit wraps and soft end rolls.
    puff=.0055*np.cos(6.4*pi*t+.76*si+1.13*np.sin(1.5*pi*t+a))
    puff+=.0079*ridge(g,.49,.09)+.0048*ridge(g,.72,.067)+.00321*ridge(g,.257,.068)
    puff+=.00219*np.sin(4*a+7.6*t)+.0012*np.sin(8*a-11*t)+.0006*np.cos(17*a+13*t)
    puff+=.00057*np.cos(68*a+.75*np.sin(14*t)+.27*np.sin(8*a))
    puff+=.0034*gauss(t,.958,.042)-.0024*gauss(t,.888,.027)+relief
    puff-=.028*smooth(.215,.03,t)
    w=.083+.04*(1-t)+.01*np.sin(t*pi)
    d=.077+.042*(1-t)+.009*np.sin(t*pi)
    zmid=-.05+.026*(1-t)**2
    return stack((w+puff)*si,yy,zmid+(d+puff)*co)

def yoke_line(a):
    # A higher front armscye leaves the sleeve cap room to roll forward
    # without doubling over the chest. Keep the zip root at the same height.
    rise=.069*gauss(abs(a),1.04,.561)*smooth(.17,.64,abs(a))
    return 1.296+.044*(1-np.cos(a))-.0036*np.sin(a)+rise

def collar_shell(a,t,relief=0):
    a,t=np.broadcast_arrays(a,t)
    side=np.where(np.signbit(a),-1,1);q=abs(a)
    tip=smooth(1.38,0,q)
    opening=(.023+(.722+.065*side)*smooth(-.016,1.155,t))*smooth(1.68,0,q)
    angle=side*(q+opening)
    co=np.cos(angle);si=np.sin(angle)
    # Leave room for the scarf wrapped over the nape, clear of the bun.
    low=yoke_line(a)
    top=1.554-.048*co-.016*tip+.011*si+.0032*np.sin(angle*3-.6)
    top-=.078*smooth(.433,-.887,co)
    y=low+(top-low)*t
    # Shaped storm collar rising from the shoulder to the standing band.
    # The outer shell and lining are mitred at the same cut edge.
    stand=smooth(.19,.82,t)
    neckband=smooth(.72,1,t)
    rx=.183-.068*stand+.0021*neckband
    depth=.147-.044*stand+.0017*neckband
    center=-.042-.006*stand
    bead=.00129*np.cos(4.0*angle+2.16*t)+.00063*np.cos(8*angle-4.87*t)
    bead+=.0016*ridge(t,.696+.107*np.sin(2*angle),.102)
    bead+=.00127*gauss(t,.962,.022)-.00061*gauss(t,.916,.028)+relief
    pt=stack((rx+bead)*si,y,center+(depth+bead)*co+.0168*tip)
    base=coat_shell(angle,np.minimum(y,1.471),.00127+relief)
    blend=smooth(-.021,.611,t)
    joined=mix(base,pt,blend[...,None])
    joined[...,2]+=.0051*tip*np.sin(t*pi)
    return joined

# The armhole and sleeve share one sampled, skinned edge. The seam runs
# through the lower torso and both sides of the shoulder yoke.
vmin,vmax=-.215,.617
vcenter,vspan=(vmax+vmin)*.5,(vmax-vmin)*.5
split=np.arcsin(-vcenter/vspan)
angles=np.r_[np.linspace(-pi/2,split,19)[:-1],np.linspace(split,pi/2,24)]
bands=vcenter+vspan*np.sin(angles)
bands[18]=0
def hole(t):
    slope=np.clip((t-vcenter)/vspan,-1,1)
    return (.676+.181*slope)*np.sqrt(np.maximum(0,1-slope*slope))
def pattern(a,v):
    a,v=np.broadcast_arrays(a,v)
    base=coat_shell(a,yoke_line(a)+.198*v)
    top=collar_shell(a,np.maximum(0,v))
    return np.where((v>=0)[...,None],top,base)
def panels(T,m,upper):
    for s in (-1,1):
        for back in (False,True):
            levels=np.r_[bands[18:],np.linspace(vmax,1,18)[1:]] if upper else bands[:19]
            u,v=np.meshgrid(np.linspace(0,1,39),levels)
            q=(pi/2-hole(v))*u
            a=s*(pi-q if back else q)
            if upper:
                # The center edges sit inside the zipper tapes at the throat.
                if not back:a[:,0]=s*.0001
                p=collar_shell(a,v)
                uv=uv2(a*.736,(1-v)*1.051)
                T.grid(m['shell'],p,uv,neck,(s<0)!=back)
                T.grid(m['lining'],collar_shell(a,v,-.00336),uv,neck,(s>0)!=back)
            else:
                # Keep the torso and armscye on the same sampled ring.
                a0=a[:1];start=yoke_line(a0)+.198*vmin
                a=np.vstack((np.broadcast_to(a0,(62,39)),a))
                y=np.vstack((mix(.822,start,np.linspace(0,1,63)[:-1,None]),yoke_line(a[62:])+.198*v))
                p=coat_shell(a,y)
                p[-1]=collar_shell(a[-1],0)
                T.grid(m['shell'],p,uv2((a/pi+1)*2.37,(1.51-y)*4.86),torso,(s<0)!=back)

def cap_start(a):
    return 1.296-.048*smooth(-.12,-.988,np.sin(a))

def cap_surface(c,s,b,t):
    b,t=np.broadcast_arrays(b,t)
    si=np.sin(b);co=np.cos(b)
    side=smooth(-.61,.77,si)
    under=smooth(-.12,-.988,si)
    y0=cap_start(b)
    start=sleeve_shell(c,s,b,y0)
    base2=sleeve_shell(c,s,b,y0+.003)
    v=vcenter+vspan*si
    a=s*(pi/2-(.676+.181*si)*co)
    end=pattern(a,v)
    length=np.maximum(.018,end[...,1]-start[...,1])
    # Cubic shoulder profile, round over the deltoid, relieved below the arm.
    control1=start+(base2-start)*(.39*length/.003)[...,None]
    control1[...,0]+=s*(.005*side-.009*under)
    control2=mix(start,end,.6)
    control2[...,0]=end[...,0]+s*(.62*(start[...,0]*s-end[...,0]*s)+.032*side-.008*under)
    control2[...,1]=end[...,1]-(.33-.252*side)*length
    control2[...,2]=mix(start[...,2],end[...,2],.855)-co*(.008+.003*side)
    v0=(1-t)[...,None];v1=t[...,None]
    p=v0**3*start+3*v0*v0*v1*control1+3*v0*v1*v1*control2+v1**3*end
    # Slight puckering next to the sleeve tape and a compression line at the armpit.
    dark=-.00112*gauss(t,.925,.046)+.00059*gauss(t,.961,.032)
    dark-=.00216*gauss(t,.395+.138*si,.114)*gauss(si,-.33,.52)
    p+=stack(s*si,side*.75,co)*(dark*bath(t)**.35)[...,None]
    return p

def sleeve_panels(T,m,c,s,wrist):
    beta=np.r_[angles,pi-angles[-2::-1]]
    a,t=np.meshgrid(beta,np.linspace(0,1,63))
    top=cap_start(a)
    y=mix(wrist[1]-.008,top,t)
    lower=sleeve_shell(c,s,a,y)
    b,f=np.meshgrid(beta,np.linspace(0,1,25))
    cap=cap_surface(c,s,b,f)
    p=np.vstack((lower[:-1],cap))
    vt=np.vstack(((1.50-y[:-1])*4.7,(1.50-top[:1]-.158*f)*4.7))
    uv=uv2((np.vstack((a[:-1],b))+pi)*.335,vt)
    # The far edge shares body weights exactly, underneath the narrow welt.
    # Let the gusset take up movement below the armpit as the elbow lifts.
    # The outside remains attached to the arm until the top of the sleeve.
    under=smooth(-.227,-.925,np.sin(beta))
    distance=np.vstack(((y[:-1]-top[:-1])/.158,f))
    fractions=smooth(.075-.452*under,.993,distance).ravel()
    def arm(p):
        sleeveWeights=sleeve(s)(p)
        topWeights=torso(p)
        return {k:sleeveWeights.get(k,0)*(1-fractions)+topWeights.get(k,0)*fractions
                for k in sorted(set(sleeveWeights)|set(topWeights))}
    T.grid(m['shell'],p,uv,arm,s<0)
    return cap
def raglan_trim(T,m,c,s):
    b=np.r_[angles,pi-angles[-2::-1]]
    edge=cap_surface(c,s,b,1)
    def normal(p):
        return N((p-v3(s*.189,1.34,-.065))*[.26,.89,1.17]+v3(.039*s,0,0))
    T.pipe(m['seam'],edge+normal(edge)*.00022,.00135,torso,segments=7)
    row=cap_surface(c,s,b,.966)
    T.stitches(m['thread'],row+normal(row)*.00077,normal,torso,step=.00386,width=.00051)

def hood_shell(u,t,relief=0):
    # The crown hangs below the two collar attachments. Lay both lobes
    # against the same fitted panels as the coat, clear of the sleeve caps.
    u,t=np.broadcast_arrays(u,t)
    low=-.311+.624*u*u-.041*u-.048*gauss(u,.25,.41)
    top=.551+.139*u*u-.043*u
    v=mix(low,top,t)
    # Widen by yoke height so the rising side seams do not turn back
    # across the bottom edge of the pattern.
    a=pi+u*(.597+.119*smooth(-.28,.62,v))-.009*(1-v)
    base=coat_shell(a,yoke_line(a)+.198*v)
    collar=collar_shell(a,np.maximum(0,v))
    p=mix(base,collar,smooth(-.038,.046,v)[...,None])
    # Weight gathers at the rounded lower turn. A shallow diagonal tuck
    # separates it from the open lip, pressed flatter beneath the scarf.
    edge=smooth(1,.599,abs(u))
    tuck=.485-.12*u+.157*u*u
    loft=.011+.0114*gauss(t,.258-.05*u,.266)+.014*gauss(t,.827-.046*u,.192)
    loft-=.0084*gauss(t,tuck,.115)+.0087*gauss(u,.238,.277)*gauss(t,.711,.302)
    loft-=.0062*gauss(u,-.611+.237*t,.112)*gauss(t,.371,.316)
    loft-=.0039*gauss(u,.582+.199*t,.092)*gauss(t,.568,.366)
    loft+=.0033*gauss(t,.965,.052)-.0016*gauss(t,.894,.035)
    loft*=.236+.764*smooth(-.052,.286,t)
    dr=mix(-.0042,loft,edge)+relief
    return p+stack(np.sin(a)*dr,0,np.cos(a)*dr)

def folded_hood(T,m):
    u,t=axisSamples(43,65,(-1,1))
    p=hood_shell(u,t)
    T.grid(m['fold'],p,uv2(.64*u,4.86*(1.55-p[...,1])),torso)
    # Close the folded edge back into the yoke. The same weights on each
    # side of a turn stop it shearing away when Mara reaches forward.
    u,r=axisSamples(8,65,(-1,1))
    for end in (0,1):
        lip=hood_shell(u,end)
        inner=hood_shell(u,end,-.032 if end else -.013)
        turn=mix(lip,inner,r[...,None])
        turn[...,1]+=(.0043*bath(r)-.019*r if end else -.0048*bath(r)+.011*r)
        T.grid(m['fold'],turn,uv2(u*.64,r*.17),torso,bool(end))
    outer=lambda p:N((p-v3(0,1.384,-.063))*[.86,.52,1])
    t=np.linspace(0,1,48)
    line=.024*bath(t)
    T.pipe(m['seam'],hood_shell(line,t,.00049),.00091,torso)
    for side in (-1,1):
        T.stitches(m['thread'],hood_shell(line+side*.041,t,.00089),outer,torso,.0042,.00063)
    u=np.linspace(-.932,.932,76)
    T.pipe(m['fold'],hood_shell(u,1),.00241,torso,8)
    T.stitches(m['thread'],hood_shell(u,.064,.0011),outer,torso,.0041,.00066)
    T.stitches(m['thread'],hood_shell(u,.934,.0011),outer,torso,.0041,.00066)

def fabric_set(actor):
    if hasattr(actor,'cloth_mats'):return actor.cloth_mats
    e=actor.e
    actor.cloth_mats={
        'shell':actor.fabric('Drill','Oilskin | amber sailcloth','fabric',(.94,.862,.738),1,.85),
        'fold':actor.fabric('Drill','Oilskin | aged fold','fabric',(.846,.772,.679),.988,.78),
        'lining':actor.fabric('Drill','Lining | graphite ripstop','fabric',(.025,.065,.369)),
        'knit':actor.fabric('Madder','Wool | madder','fabric',(.67,.53,.61)),
        'welt':actor.fabric('Madder','Wool | rib welt','fabric',(.34,.29,.32)),
        'rubber':e.material('Rubber | vulcanised',(.009,.011,.011),.665),
        'thread':e.material('Stitch | flax',(.51,.258,.079),.77,kind='fabric'),
        'stitch':e.material('Stitch | tarred',(.049,.036,.024),.74,kind='fabric'),
        'brass':actor.fabric('Brass','Fastenings | brushed brass','standard',(.81,.79,.75),.93),
        'leather':actor.fabric('Hide','Leather | oiled pull','standard'),
        'tape':e.material('Tape | reflective',(.355,.373,.302),.49,.13,kind='fabric'),
        'seam':e.material('Piping | dark ochre',(.191,.064,.0076),.7,kind='fabric')}
    return actor.cloth_mats

def coat(actor):
    e=actor.e;T=Tailor(actor,True);m=fabric_set(actor)
    panels(T,m,False)
    # Reinforced doubled hem.
    a,y=axisSamples(7,113,(-pi,pi),(.819,.85))
    T.grid(m['fold'],coat_shell(a,y,.0016),uv2((a/pi+1)*2.38,(1.51-y)*4.86),torso)
    a=np.linspace(-pi,pi,145)
    T.pipe(m['seam'],coat_shell(a,.820,.0003),.00225,torso)
    T.stitches(m['thread'],coat_shell(a,.846,.002),lambda p:N((p-v3(0,0,-.045))*[1,0,1]),torso)
    for s in [1,-1]:
        j=19 if s==1 else 38
        shoulder,arm,wrist=T.P[j],T.P[j-1],T.P[j-2]
        c=sleeve_profile(s,shoulder,arm,wrist)
        sleeve_panels(T,m,c,s,wrist)
        raglan_trim(T,m,c,s)
        a,y=axisSamples(10,57,(-pi,pi),(wrist[1]-.018,wrist[1]+.042))
        T.grid(m['fold'],sleeve_shell(c,s,a,y,.0023),uv2((a+pi)*.287,(1.5-y)*4.7),sleeve(s),s<0)
        a=np.linspace(-pi,pi,61)
        for d in [-.017,.04]:
            T.pipe(m['seam'],sleeve_shell(c,s,a,wrist[1]+d,.0024),.00159,sleeve(s))
    # Dark knitted inner ring closes the neckline under the loose scarf.
    a,t=axisSamples(18,73,(-pi,pi))
    c=np.cos(a);si=np.sin(a)
    radius=.060+.033*(1-t)
    T.grid(m['welt'],stack(si*radius,1.406+t*(.13-.021*c),-.046+c*radius),uv2((a+pi)*.6,1-t),neck)
    a,t=axisSamples(60,145,(-pi,pi))
    T.grid(m['knit'],scarf_shell(a,t),uv2((a+pi)*.467+.1*np.sin(t*pi),1.28-t+.112*np.sin(a)),neck)
    a,t=axisSamples(10,145,(-pi,pi))
    roll=scarf_shell(a,1)
    q=stack(.056*np.sin(a),1.509-.021*np.cos(a),-.045+.059*np.cos(a))
    inside=mix(roll,q,t[...,None]);inside[...,1]+=.0058*np.sin(t*pi)
    T.grid(m['welt'],inside,uv2((a+pi)*.61,t*.25),neck)
    for v in [.01,.994]:
        a=np.linspace(-pi,pi,167)
        T.pipe(m['welt'],scarf_shell(a,v,-.0005),.0034,neck)
    a,t=axisSamples(9,145,(-pi,pi),(.934,.998))
    T.grid(m['welt'],scarf_shell(a,t,.00085),uv2((a+pi)*.62,(1-t)*.96),neck)
    # Back the open V of the collar with bias-knit shirting. This insert follows
    # the same fitted chest surface under the two zipper tracks.
    a,t=axisSamples(24,28,(-1,1))
    y=1.2965+.105*t;half=.032+.448*smooth(.018,1.19,t*.586)
    p=coat_shell(a*half,y,.0022+.0016*np.cos(7*a+.61*t))
    T.grid(m['welt'],p,uv2(a*.127,t*-.518),torso)
    folded_hood(T,m)
    panels(T,m,True)
    for s in [-1,1]:
        a=np.linspace(.0001,pi,78);t=np.linspace(0,1,56)
        T.pipe(m['rubber'],collar_shell(a*s,1,-.002),.00355,neck,8)
        T.pipe(m['seam'],collar_shell(a*s,.947,.0001),.00119,neck,6)
        T.pipe(m['rubber'],collar_shell(.0001*s,t,.0002),.0031,neck,8)
        T.pipe(m['seam'],collar_shell(.055*s,t,.0004),.00125,neck)
        T.stitches(m['thread'],collar_shell(.038*s,t,.00033),lambda p:N((p-v3(0,0,-.045))*[1,0,1]),neck,step=.0038,width=.00052)
    from wool import scarf_return
    scarf_return(T,m)
    from hardware import trim
    trim(T,m)
    from emblem import badge
    badge(T,m)
    T.complete('Mara | Storm coat')
