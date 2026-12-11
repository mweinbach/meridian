from geo import *
from performance import pose_delta,face_pose

def align(old,new):
    x=unit(old);y=unit(new)
    k=np.cross(x,y);a=norm(k)
    if a<1e-9:return np.eye(3)
    return Rot.from_rotvec(k/a*atan2(a,x@y)).as_matrix()
def leg_ik(rig,thigh,hip,foot,side):
    a,b,c=rig.P[[thigh,thigh-1,thigh-2]]
    upper,lower=norm(b-a),norm(c-b)
    to=unit(foot-hip);span=min(upper+lower-.00007,norm(foot-hip))
    d=(upper*upper+span*span-lower*lower)/(2*span)
    bend=v3(.098*side,0,1);bend=unit(bend-to*(to@bend))
    knee=hip+to*d+bend*np.sqrt(np.maximum(0,upper*upper-d*d))
    end=hip+to*span
    return (align(b-a,knee-hip)@rig.R[thigh],align(c-b,end-knee)@rig.R[thigh-1]),end
def step_foot(phase,fast):
    stance=.29 if fast else .588
    stride=2.68 if fast else 1.36
    start=.323 if fast else .363
    toe=stance-(.14 if fast else .165)
    tip=47 if fast else 34
    heel=-6 if fast else -14
    def contact(q):
        pitch=heel*(1-smooth(0,.089 if fast else .127,q))+tip*smooth(toe,stance+.013,q)
        pivot=v3(0,-.0847,-.047 if pitch<=0 else .159)
        return v3(0,0,start-stride*q)+pivot-rx(pitch)@pivot,pitch
    if phase<=stance:return contact(phase)
    a,pa=contact(stance);b,pb=contact(0)
    u=(phase-stance)/(1-stance)
    # The swing has matching takeoff and touchdown velocity with an earlier,
    # higher heel recovery in the faster clip.
    m=-stride*(1-stance)*(.61 if fast else 1)
    z=mix(a[2],b[2],smooth(0,1,u))+m*u*(1-u)*(1-2*u)
    lift=(.231 if fast else .083)*np.sin(pi*u)**1.42*(1.13-.71*u)
    y=mix(a[1],b[1],smooth(0,1,u))+lift
    pitch=mix(pa,pb,smooth(.03,.89,u))+(42 if fast else 11.5)*np.sin(1.35*pi*u)*np.sin(pi*u)
    return v3(0,y,z),pitch

def pose(rig,cycle,fast=False,jump=False):
    wave=cycle*2*pi
    z=sin(wave-.42);l=cos(wave-.072)
    shift=(.032 if not fast else .019)*-z
    h=-.048-.025*cos(2*wave-.55) if not fast else -.066-.046*cos(2*wave-1.50)
    rt=v3(shift,h,.005*np.sin(2*wave))+rig.P[51]
    pitch=3 if not fast else 6.5
    twist=(5.7 if not fast else 8.92)*l
    roll=(2.49 if not fast else 3.3)*sin(wave+.8)
    hipRotation=ry(twist)@rz(roll)@rx(pitch)@rig.R[51]
    if jump:
        rt=rig.P[51]+v3(0,-.025,0);hipRotation=rx(6.2)@ry(-5)@rig.R[51]
    jointWorld={51:hipRotation}
    p=pose_delta(rig,0.)
    p[42]=ry(-twist*.661)@rz(-roll*.56)@rx(2.8 if fast else 1.5)
    p[41]=ry(-twist*.62)@rz(-roll*.23)@rx((3.7 if fast else .6)+.73*sin(wave*2))
    p[40]=ry(-twist*.77)@rz(-roll*.21)@rx(-1.77+.58*cos(wave*2))
    p[1]=ry(twist*.38)@rx(-pitch*.52+.36*cos(2*wave))
    p[0]=ry(twist*.62-.76)@rx(-pitch*.41+(.76 if not fast else -3.5)-.77*sin(2*wave))@rz(.52*z)
    p[52]=ry(.638)@rx(-.5)
    p[53]=ry(-.638)@rx(-.5)
    drift=[]
    for side,thigh,d in [(1,46,0),(-1,50,19)]:
        hip=rt+hipRotation@rig.R[51].T@(rig.P[thigh]-rig.P[51])
        local=(cycle+(.5 if side>0 else 0))%1
        q,angle=step_foot(local,fast)
        xyz=rig.P[thigh-2]+q
        xyz[0]=side*((.083 if fast else .092)+.014*np.sin(local*2*pi)**2)
        if jump:
            xyz[2]=.17 if side==1 else -.34;xyz[1]=.284 if side==1 else .231
            angle=8 if side==1 else 42
        legs,actual=leg_ik(rig,thigh,hip,xyz,side)
        drift.append(actual-xyz)
        jointWorld[thigh]=legs[0]
        jointWorld[thigh-1]=legs[1]
        jointWorld[thigh-2]=ry(side*(3.4 if fast else 5.6))@rx(angle)@rig.R[thigh-2]
        # Opposed arm swing about the shoulder, with more elbow flexion in
        # the recovery phase. Keep the padding of both sleeves clear of the hips.
        swing=cos(local*2*pi-.16)
        arc=(32 if fast else 17.2)*swing
        lift=7.5 if fast else 0
        rollarm=-(19.65-lift)*side
        p[20+d]=rz(-side*1.54)@ry(side*(-1.98+1.49*swing))
        p[19+d]=rx(arc+(25.7 if fast else 5.31))@rz(rollarm)@ry(side*(-5))
        p[18+d]=rx((-55 if fast else -16.9)+swing*(10.5 if fast else 4.7))@rz(-side*(23.3 if fast else 18.2))
        p[17+d]=ry(side*13.3)@rz(-side*(2.67 if fast else -1.66))
        if jump:
            p[19+d]=rx(side*14)@rz(side*12)
            p[18+d]=rx(-25.4)@rz(-side*22)
        if fast:
            for finger in [7,10,13,16]:
                for seg in range(3):
                    i=finger-seg+d;p[i]=rz(-side*22)@p[i]
    local={node:rig.local_rotation(node,delta) for node,delta in p.items()}
    for i,v in jointWorld.items():
        local[i]=jointWorld[rig.parents[i]].T@v if i!=51 else v
    return rt,local,np.asarray(drift)
def cycles(rig):
    e=rig.e
    for clip,duration,fast,jump in [('Headway',.932,False,False),('Hurry',.576,True,False),('Vault',.736,False,True)]:
        t=np.linspace(0,1,57 if not jump else 3)
        key=[pose(rig,u if not jump else .093,fast,jump) for u in t]
        times=t*duration
        e.track(clip,51,'translation',times,np.array([k[0] for k in key]))
        for i in key[0][1]:
            R=Rot.from_matrix([k[1][i] for k in key])
            e.track(clip,i,'rotation',times,R.as_quat())
        for node,channels in rig.channels:
            v=face_pose(0);v[20]=.176 if fast else .083
            e.track(clip,node,'weights',[0,duration],[[v[i] for i in channels]]*2)
if __name__=='__main__':
    from keeper import Keeper
    rig=Keeper()
    for fast in [False,True]:
        print('run' if fast else 'walk')
        for u in np.linspace(0,1,21):
            root,loc,d=pose(rig,u,fast);print(round(u,2),(d*1000).round(1).flatten(),(step_foot(u,fast)[0]*1000).round(1),round(step_foot(u,fast)[1],1))
