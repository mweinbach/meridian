"""Gesture acting layered under the two world-space arm constraints."""
from performance import *
from grip import wheel_grip, bell_grip, repair_glove

def gesture(actor, bell, tick):
    clock = (5.602 if bell else 4.732) + tick/60
    pose = pose_delta(actor, clock)
    follow = smooth(0,29,tick) * (1-smooth(56,105,tick))
    recoil = smooth(38,55,tick) * (1-smooth(57,86,tick))
    side = 1 if bell else -1
    # Shift weight onto the leading foot. The actor acquires the handhold
    # with her eyes before her arm travels and looks up ahead of the release.
    lean = (5.3 if bell else 11.8) * follow
    pose[42] = rx(lean*.45) @ pose[42]
    pose[41] = rx(lean*.33) @ ry(side*(4.5*follow)) @ pose[41]
    pose[40] = rx(lean*.22) @ ry(side*(3.1*follow)) @ pose[40]
    pose[1] = rx((4 if bell else 2.4)*follow) @ pose[1]
    pose[0] = rx((10.1 if bell else 8.4)*follow-5.1*recoil) @ pose[0]
    for i in [52,53]:
        pose[i] = rx(6.4*follow-7.7*recoil) @ pose[i]
    # Keep the wrist anatomically articulated when the upper and forearm
    # reach an authored point. Wrap the fingers around the pull or rim.
    if bell:
        bell_grip(actor,pose,tick)
    else:
        wheel_grip(actor,pose,tick)
    off = 19 if bell else 0
    pose[19+off] = rx(7.6*follow) @ pose[19+off]
    pose[18+off] = rx(-9.3*follow) @ pose[18+off]
    return pose,face_pose(clock)

def interactions(actor):
    repair_glove(actor)
    for clip,bell,end in [('Test the line',False,182),('Stand the watch',True,356)]:
        # The rotating props and hand contacts share the 60 Hz shot clock.
        ticks=np.r_[np.arange(109),np.arange(114,end,6),end]
        acting=[gesture(actor,bell,float(t)) for t in ticks]
        for index in acting[0][0]:
            turns=Rot.from_matrix([actor.local_rotation(index,p[index]) for p,face in acting])
            actor.e.track(clip,index,'rotation',ticks/60,turns.as_quat())
        for node,channels in actor.channels:
            actor.e.track(clip,node,'weights',ticks/60,[[face[i] for i in channels] for p,face in acting])
