from geo import *

DURATION=24.
def signals(data):
    a=np.array(data)
    return PchipInterpolator(a[:,0],a[:,1:],axis=0)

# Time the head, fixations and blinks separately. The eyes acquire a point
# before the head and the neck lags the upper spine by a few frames.
look=signals([(0,4,2.2,-2),(1.7,5.6,1.7,-2.5),(3.1,9,0,-1.2),(4.2,9.8,.8,-1.1),
              (5.5,1,4.2,1.2),(6.7,-4.2,5.8,2.3),(7.8,-3.4,5.4,2.2),(9.4,-16.8,1.4,1.5),
              (10.9,-18.2,.25,.2),(12.8,-15.5,-2.4,-.9),(14.2,-13.1,-2.7,.1),
              (15.7,-4,1.2,-1.6),(16.8,6,3.3,-2),(18.3,9.5,2.2,-2.6),(19.5,14,-.5,-1.4),
              (20.8,14.7,-.9,-.7),(22.2,7.6,1.4,-1.4),(24.,4,2.2,-2)])
gaze=signals([(0,1.7,-.65),(.62,1.82,-.5),(.72,2.3,.28),(1.6,2.3,.1),
              (2.06,2.75,-.6),(2.19,6,-2.1),(3.9,2.8,-.22),(4.28,2,-.2),(4.41,-5.1,4.5),(5.94,-1.8,2.8),
              (6.7,-2.9,3.9),(7.1,-2.86,3.6),(7.89,-2.9,3.5),(8.04,-9.7,-1.66),(9.17,-3.45,-1.2),
              (9.92,-3,-1.1),(10.41,-3.2,-.2),(11.13,-3.18,-.4),(11.23,-.64,-4.68),(12.55,-1,-1.56),
              (13.5,-1,-1.84),(14.28,-.35,-1.45),(14.39,8.6,1.68),(15.86,5.4,.77),(17.06,.4,.75),
              (17.75,.4,.8),(17.83,1.04,.6),(18.45,3,.65),(18.56,6,-1.4),(20.3,2.6,.5),
              (21.1,3,.5),(21.24,-4.5,1.1),(22.6,-1,.2),(24.,1.7,-.65)])
brows=signals([(0,.065,.045,.06,.12,.11,.045,.085),(2,.07,.042,.06,.14,.105,.048,.07),
               (3.25,.09,.23,.13,.05,.05,.018,.09),(4.3,.1,.16,.09,.04,.1,.07,.1),
               (6.4,.02,.01,.01,.24,.21,.12,.24),(7.7,.02,.01,.015,.2,.23,.13,.2),
               (9.14,.08,.12,.08,.105,.1,.058,.13),(10.85,.15,.19,.23,.06,.055,.022,.11),
               (12.65,.17,.2,.245,.045,.045,.025,.115),(14.9,.045,.07,.085,.17,.12,.09,.135),
               (16.67,.03,.08,.02,.22,.145,.15,.19),(18.45,.04,.082,.071,.19,.13,.109,.21),
               (19.96,.11,.16,.18,.036,.042,.025,.27),(21.8,.13,.13,.17,.05,.03,.037,.227),
               (24.,.065,.045,.06,.12,.11,.045,.085)])
def face_pose(t,watch=False):
    blink=0
    for center,dur in [(1.284,.105),(4.49,.108),(6.90,.132),(8.07,.089),(11.31,.092),(14.43,.122),(15.01,.091),(18.62,.11),(21.32,.108),(23.13,.114)]:
        if watch and center==8.07:
            center=7.65
        x=(t-center)/dur
        blink+=smooth(-.92,-.13,x)*(1-smooth(.12,1.36,x))
    jaw,bl,br,fl,fr,sq,sm=brows(t)
    weights={0:jaw*(.77+.18*cos(pi*t/2)),10:.026+.046*(sin(pi*t/6)**2),12:sm,
            13:bl,14:br,15:fl,16:fr,17:.077+blink*.913,20:sq*(1-blink),23:.02*(1-blink)}

    if watch:
        # The first portrait cuts in just before the signal flash. A short
        # squeeze precedes the brow lift, then one lid settles into the wind.
        close=smooth(8.675,8.752,t)*(1-smooth(8.803,8.976,t))
        shield=smooth(8.63,8.81,t)*(1-smooth(8.93,9.64,t))
        notice=smooth(8.84,9.21,t)*(1-smooth(9.33,10.48,t))
        release=smooth(9.21,9.69,t)*(1-smooth(9.72,10.85,t))
        lid=.054+.041*smooth(1.5,2.65,t)*(1-smooth(3.2,4.15,t))
        weights[17]=min(.998,weights[17]+(1-blink)*lid+close*.92)
        weights[20]=min(.65,sq+.056+.29*shield+.06*release)*(1-max(close,blink))
        weights[13]+=.136*notice
        weights[14]+=.087*notice
        weights[15]+=.142*shield
        weights[16]+=.174*shield
        weights[0]+=.097*notice
        weights[12]=max(.018,sm-.076*notice+.048*release)
        weights[23]+=.068*shield+.032*release
    return weights

def pose_delta(actor,t):
    wave=t*pi*2/DURATION
    breath=sin(wave*6+.2)*.82+sin(wave*5-1.7)*.18
    shift=sin(wave*2-.65)
    yaw,pitch,tilt=look(t)
    data={42:rz(1.51+.88*shift)@ry(-2.8+sin(wave*3)*.42)@rx(1.1+breath*.41),
          41:rz(-1.5-.48*shift)@ry(1.9+.07*yaw)@rx(-.7-.79*breath),
          40:rz(-.33*shift)@ry(-.9+ .09*yaw)@rx(-.96-.30*breath),
          1:ry(yaw*.25)@rx(.28*pitch+.52+breath*.45)@rz(.36*tilt),
          0:ry(yaw*.75)@rx(pitch*.72+.11*cos(wave*9)+breath*.18)@rz(.64*tilt),
          44:ry(5.3),48:ry(-8.8)}
    ey,ep=gaze(t)
    for node,sign in [(52,-1),(53,1)]:
        data[node]=ry(ey-sign*.72)@rx(ep)
    for sign,d in [(1,0),(-1,19)]:
        sway=sin(wave*3+sign*1.56)
        data[20+d]=rz(sign*(-2.05+.78*breath-.22*sway))@ry(sign*(-2-.84*breath))
        data[19+d]=rx(5.5-2*sign+sway)@rz(-sign*(19.9+sign*.31+.48*breath))
        data[18+d]=rx(-15.25+sign*2.5+.75*breath-.6*sway)@rz(-sign*(18.12+.64*sign))
        data[17+d]=ry(sign*(6.25+1.6*sway))@rz(sign*.78)
        for finger,k in enumerate((4,7,10,13,16)):
            for seg in (0,1,2):
                bend=([8,9,9] if finger==0 else [11,19,11])[seg]+(finger-1)*2.25+(sway+.4*shift)*.84
                data[k-seg+d]=rz(-sign*bend)
    return data
# Eye rotation is sampled at the shot clock during the short fixations.
# Offsets settle to zero on either side of the cut and across the loop.
fixations=signals([(0,0,0),(1.79,0,0),(1.89,-.45,.31),(2.02,-.41,.27),(2.21,0,0),
                   (8.55,0,0),(8.681,0,0),(8.77,2.23,1.12),(8.95,2.1,1.02),
                   (9.08,-2.3,-2.68),(9.41,-1.93,-2.46),(9.47,-1.08,-2.03),
                   (9.87,-.93,-1.91),(9.957,.188,-1.1),(10.39,0,0),(24.,0,0)])

def performance(actor):
    e=actor.e;args='On watch'
    times=np.linspace(0,DURATION,int(DURATION*12)+1)
    poses=[pose_delta(actor,t) for t in times]
    for node in poses[0]:
        rot=[actor.local_rotation(node,ds[node]) for ds in poses]
        if node in (52,53):
            # Merge integer ticks first. Close double times can be equal
            # once stored as float32 key times in glTF.
            eyeTimes=np.unique(np.r_[np.arange(0,int(DURATION*60)+1,5),
                                     np.arange(103,140),np.arange(468,631)])/60
            eye=[]
            for t in eyeTimes:
                ey,ep=gaze(t)+fixations(t)
                ey+=.72 if node==52 else -.72
                eye.append(actor.local_rotation(node,ry(ey)@rx(ep)))
            e.track(args,node,'rotation',eyeTimes,Rot.from_matrix(eye).as_quat())
        elif node in (0,1):
            for i,t in enumerate(times):
                brace=smooth(8.65,8.84,t)*(1-smooth(8.88,9.31,t))
                lift=smooth(8.99,9.39,t)*(1-smooth(9.71,10.45,t))
                amount=.68 if node==0 else .32
                delta=rx((2.4*brace-1.42*lift)*amount)@rz(-.82*amount*brace)@poses[i][node]
                rot[i]=actor.local_rotation(node,delta)
            e.track(args,node,'rotation',times,Rot.from_matrix(rot).as_quat())
        elif node in (44,48):
            e.track(args,node,'rotation',[0,DURATION],Rot.from_matrix(rot[:2]).as_quat())
        else:
            e.track(args,node,'rotation',times,Rot.from_matrix(rot).as_quat())
    ts=np.linspace(0,DURATION,int(DURATION*60)+1)
    expr=[face_pose(t,watch=True) for t in ts]
    for node,channels in actor.channels:
        e.track(args,node,'weights',ts,[[pose[i] for i in channels] for pose in expr])
