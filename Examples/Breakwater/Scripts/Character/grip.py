"""Poses for the keeper's gloves, authored in each handhold's rotating frame."""
from geo import *

# Angles in degrees, fitted to the skinned glove against the two prop
# profiles. Each finger supplies three flexions plus its lateral spread.
# The thumb uses absolute bend, side angle and axial roll for opposition.
_VALVE = (
    (40.5059, 27.2475, 54.9826, 7.8391),
    (37.0844, 47.5594, 53.3798, 0.8620),
    (43.3305, 45.2012, 48.3555, -0.9268),
    (27.6385, 37.7167, 38.1737, -5.7354),
)
_THUMB = (
    (34.7720, 26.0751, -26.8529),
    (46.1211, -9.7809, -51.8207),
    (33.6207, -43.3808, -41.2276),
)

_CORD = (
    (32.9127, 76.4164, 66.6387, 2.2155),
    (37.5968, 85.8254, 75.0000, 5.4223),
    (45.8651, 80.3507, 75.0000, 0.3809),
    (22.0000, 65.4302, 63.1317, -5.4620),
)
_CORD_THUMB = (
    (18.0000, 23.7318, -25.7983),
    (16.4871, 0.5935, -60.2237),
    (33.7580, -45.8417, -41.4448),
)

def blend_turn(start, end, amount):
    if amount <= 0: return start
    if amount >= 1: return end
    return start @ Rot.from_rotvec(Rot.from_matrix(start.T @ end).as_rotvec() * amount).as_matrix()

def palm_axes(actor, hand):
    p = actor.P
    knuckles = [hand-i for i in (10,7,4,1)]
    across = p[knuckles[0]] - p[knuckles[-1]]
    along = unit(p[knuckles].mean(0) - p[hand])
    normal = unit(np.cross(across, along))
    return np.column_stack([np.cross(along, normal), along, normal if hand == 36 else -normal])

def wrap(pose, hand, axes, fingers, thumb, approach, loaded, opposition):
    # Open the thumb web on approach. Flex each phalanx only once the
    # fingertips have cleared the far side of the wheel or cord.
    def curl(node, turns, strength, lead=0):
        previous = np.eye(3)
        for k,turn in enumerate(turns):
            relative = previous.T @ turn
            if k == 0 and lead:
                relative = rx(lead*(1-loaded)) @ relative
            delta = axes @ relative @ axes.T
            pose[node-k] = blend_turn(pose[node-k], delta, strength*approach)
            previous = turn
    for i,(base, middle, tip, spread) in enumerate(fingers):
        turns = [rx(a) @ rz(spread) for a in (base, base+middle, base+middle+tip)]
        curl(hand-10+3*i, turns, loaded)
    turns = [rx(bend) @ rz(-side) @ ry(roll) @ rz(32) for bend,side,roll in thumb]
    curl(hand-13, turns, .85+.15*loaded, opposition)

def aim_wrist(actor, pose, hand, frame, amount):
    # The engine constrains the hand's origin and preserves its animated
    # orientation. Remove the parent's animated turn so the palm follows
    # the moving prop, independent of the torso's weight shift.
    parent = actor.parents[hand]
    upstream = np.eye(3)
    while parent in actor.parents:
        upstream = pose.get(parent, np.eye(3)) @ upstream
        parent = actor.parents[parent]
    pose[hand] = blend_turn(pose[hand], upstream.T @ frame, amount)

def wheel_grip(actor, pose, tick):
    approach = smooth(0,17,tick) * (1-smooth(82,106,tick))
    if not approach: return
    loaded = smooth(25,33,tick) * (1-smooth(66,74,tick))
    pose[39] = ry(10*approach) @ pose[39]
    axes = palm_axes(actor,36)
    rotation = np.degrees(.442*smooth(36,63,tick))
    wheel = ry(np.degrees(-1.582)-90) @ rz(rotation+9)
    frame = np.array([[-1,0,0],[0,0,-1],[0,-1,0]])
    settle = rx(16.5510) @ ry(1.4344) @ rz(-8.7065)
    aim_wrist(actor,pose,36,wheel @ frame @ settle @ rx(-19*(1-loaded)) @ axes.T,approach)
    # Keep the hand in line with the forearm as the wrist turns out of
    # the approach and relaxes after clearing the rim.
    side = 12*smooth(4,13,tick)*(1-smooth(14,24,tick)) + 44*smooth(72,88,tick)*(1-smooth(88,101,tick))
    curl = 11*smooth(2,11,tick)*(1-smooth(11,16,tick)) + 29*smooth(86,94,tick)*(1-smooth(94,103,tick))
    pose[36] = pose[36] @ axes @ rz(-side) @ rx(curl) @ axes.T
    wrap(pose,36,axes,_VALVE,_THUMB,approach,loaded,32)

def bell_grip(actor, pose, tick):
    approach = smooth(0,19,tick)*(1-smooth(64,84,tick))
    if not approach: return
    pose[20] = ry(-12*approach) @ pose[20]
    loaded = smooth(27,34,tick)*(1-smooth(46,52,tick))
    # The pull runs on a slight slant from the clapper to the stopper.
    along = unit(v3(13,113,-4))
    forward = unit(np.cross(along,v3(1,0,0)))
    rope = np.column_stack([along,forward,-np.cross(along,forward)])
    axes = palm_axes(actor,17)
    angle = .16*smooth(27,45,tick) - .423*smooth(45,59,tick) + .482*smooth(59,74,tick) - .39*smooth(74,89,tick)
    bell = ry(np.degrees(2.754)) @ rz(np.degrees(angle))
    settle = rx(3.0000) @ ry(4.0608) @ rz(-3.4698)
    aim_wrist(actor,pose,17,bell @ rope @ settle @ axes.T,approach)
    side = 34*smooth(7,17,tick)*(1-smooth(17,29,tick)) + 43*smooth(48,58,tick)*(1-smooth(63,80,tick))
    curl = -21*smooth(50,56,tick)*(1-smooth(57,64,tick))
    pose[17] = pose[17] @ axes @ rz(side) @ rx(curl) @ axes.T
    wrap(pose,17,axes,_CORD,_CORD_THUMB,approach,loaded,33)

def repair_glove(actor):
    # One imported ring-fingertip vertex is bound entirely to Pinky1.
    # Use the same two influences as its eight neighbors to avoid a long
    # triangular spur when the fingers curl separately.
    e = actor.e
    piece = next(m for m in e.g['meshes'] if m['name'] == 'Mara | Work trousers and sea boots')
    glove = piece['primitives'][0]
    def buffer(index):
        a = e.g['accessors'][index]
        offset = e.g['bufferViews'][a['bufferView']]['byteOffset']
        width = WT[a['type']]
        return np.frombuffer(e.b, dtype=DT[a['componentType']], count=a['count']*width, offset=offset).reshape(-1,width)
    joints = buffer(glove['attributes']['JOINTS_0'])
    weights = buffer(glove['attributes']['WEIGHTS_0'])
    faces = buffer(glove['indices']).reshape(-1,3)
    tip, pinky = (actor.joints.index(actor.names[n]) for n in ('RightHandRing3','RightHandPinky1'))
    for i in np.flatnonzero((joints[:,0] == pinky) & (weights[:,0] == 1)):
        neighbors = np.setdiff1d(faces[np.any(faces == i, axis=1)], [i])
        if len(neighbors) >= 3 and np.all(joints[neighbors,0] == tip):
            joints[i] = joints[neighbors[0]]
            weights[i] = weights[neighbors].mean(0)
