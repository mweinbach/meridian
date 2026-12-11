"""Re-comb Mara's tied hair and nape, retaining the hand-placed scalp guides."""
from pathlib import Path
from math import sin, cos, sqrt, pi
import argparse
import json
import random
import struct


BUN = (0.008, 0.058, -0.118)
ROOT = (0., 0., 0.)
RADIUS = (0.0464, 0.0426, 0.0421)


def unit(v):
    m = sqrt(sum(x*x for x in v))
    return tuple(x/m for x in v)


def cross(a, b):
    x, y, z = a
    u, v, w = b
    return (y*w-z*v, z*u-x*w, x*v-y*u)


def smooth(x):
    t = min(1, max(0, x))
    return t*t*(3-2*t)


def vec(*values):
    return [round(x, 6) for x in values]


def tied_hair():
    """Interleave bundles over the crown with separate, short moving tips."""
    rng = random.Random(54187)
    r = rng.uniform
    fixed, loose, silk = [], [], []
    axis = unit((0.14, 0.34, -1))
    east = unit(cross(axis, (0, 1, 0)))
    north = cross(east, axis)
    for group in range(24):
        start = 2*pi*group/24 + r(-0.084, 0.084)
        twist = r(1.16, 1.85)
        arc = r(-0.48, 0.48)
        bend = r(-0.24, 0.24)
        size = r(0.96, 1.07)
        for k in range(13):
            fine = k >= 8
            angle = start + r(-0.149, 0.149)
            roll = twist + r(-0.14, 0.14)
            bow = arc + r(-0.109, 0.109)
            eccentric = r(0.01, 0.047)
            phase = r(0, 2*pi)
            shell = size + (r(0.012,0.089) if fine else r(-0.048,0.044))
            points = []
            # Offsetting the small circle avoids concentrating all locks at
            # one pole. Both ends sink into the tie beneath the outer mass.
            for j in range(30):
                t = j/29
                inner = k < 3
                if inner:
                    u = t*4.88-2.58 + bend*sin(pi*t)
                    a = angle + roll*(t-.48) + 0.25*sin(2*pi*t+arc)
                    q = bow + eccentric*sin(13*t+phase)
                else:
                    u = 2.85-3.14*t + bend*sin(pi*t)
                    a = angle + 2.19*roll*(t-.45) + .14*sin(2*pi*t+arc)
                    q = .053+.32*bow+eccentric*sin(13*t+phase)
                x = cos(q)*sin(u)*cos(a)-sin(q)*sin(a)
                y = cos(q)*sin(u)*sin(a)+sin(q)*cos(a)
                z = cos(q)*cos(u)
                lift = shell*(0.64+0.36*smooth(t/.17)*smooth((1-t)/.14))
                lift *= .917 if inner else 1.029
                lift *= 1 + 0.036*sin(5*a+2*u)+0.025*cos(7*u-4*a)+0.013*sin(26*t+phase)
                points.append(vec(*(BUN[i]+RADIUS[i]*lift*(east[i]*x+north[i]*y+axis[i]*z)
                                    for i in range(3))))
            width = r(.00022,.00075) if fine else r(.0041,.0103)
            column = rng.choice((6,7)) if fine else rng.choice((0,1,1,2,3,4))
            guide = dict(points=points,width=round(width,6),column=column,origin=BUN,
                         roll=round(r(-.38,.38),4),twist=round(r(-.57,.57),4),
                         response=0,taper=round(r(.71,.949),3))
            (silk if fine else fixed).append(guide)
            if k < 3 or (k == 4 and group%6 == 0):
                # A wisp emerges from under an adjacent lock. Give its
                # free end curvature before wind and gravity are applied.
                theta = start + r(-.16,.16)
                sweep = r(.63,1.83)
                droop = r(.004,.017)
                pull = r(-.012,.009)
                base = r(.3,.85)
                curve = []
                for j in range(13):
                    t = j/12
                    a = theta+sweep*(t-.4)
                    u = base + .92*t
                    radius = (.63+.415*smooth(t/.46))*size + .082*sin(t*3.6)
                    normal = [sin(u)*(east[i]*cos(a)+north[i]*sin(a))+axis[i]*cos(u) for i in range(3)]
                    curve.append(vec(*(BUN[i]+RADIUS[i]*radius*normal[i]+
                                       (pull,-droop,-.009)[i]*smooth((t-.56)/.44) for i in range(3))))
                loose.append(dict(points=curve,width=round(r(.00063,.00261),6),column=rng.choice((4,5,6)),
                                  origin=BUN,roll=round(r(-.47,.47),4),twist=round(r(-.45,.45),4),
                                  response=round(r(.25,.53),4),pinned=round(r(.61,.73),4),taper=.93))
    return fixed, loose, silk


def nape(crown):
    """Taper the lower hairline into fine, individually rooted strands."""
    rng = random.Random(3867)
    r = rng.uniform
    for g in crown:
        path = g['points']
        p = path[0]
        fine = abs(p[0]) > .044 and p[1] < -.011 and p[2] < .046
        if not fine and (p[1] > -.043 or p[2] > -.012):
            continue
        for k in range(3 if fine else 2):
            phase, pull, sweep = r(0,2*pi), r(.004,.015), r(-.008,.008)
            root = r(.4,1.53)
            points = []
            for j in range(11):
                t = j/10
                # Root within the gathered hair and taper toward the skin.
                f = (1-t)*min(5,len(path)-1) + root*t
                i = min(int(f),len(path)-2)
                q = [a+(b-a)*(f-i) for a,b in zip(path[i],path[i+1])]
                x = q[0]+sweep*t+.0018*sin(7*t+phase)
                y = q[1]-pull*t*t
                z = q[2]-.0023-.0071*sin(t*pi)+.0011*cos(t*9+phase)
                if fine:
                    x += .071*q[0]*sin(pi*t)
                    z += .006*smooth(t)
                points.append(vec(x,y,z))
            yield dict(points=points,width=round(r(.00021,.00065),6),column=6+k%2,
                       response=0,origin=ROOT,roll=round(r(-.38,.38),4),taper=.945)


def feather_nape(guides):
    # Sink the broad ribbon roots into the scalp before the fine strands
    # emerge at the hairline.
    for g in guides:
        x,y,z = g['points'][0]
        temple = abs(x) > .048 and y < -.013 and z < .04
        if 'origin' in g or (not temple and (y >= -.043 or z >= -.012)):
            continue
        g['origin'] = ROOT
        g['width'] = round(min(.865*g['width'],.0051 if temple else .0085),6)
        initial = (.832,.908,.974,.995) if temple else (.763,.842,.941,.988)
        for j,f in enumerate(initial):
            x,y,z = g['points'][j]
            g['points'][j] = vec(x*f,y*(.52+.48*f),z*f)


def front_edge(model):
    """Sample the last two rows of the fitted scalp, in the groom frame."""
    with model.open("rb") as stream:
        _, _, _, size, _ = struct.unpack("<4sIII4s", stream.read(20))
        doc = json.loads(stream.read(size))
        root = next(m for m in doc["meshes"] if m["name"] == "Mara | Roots")
        a = doc["accessors"][root["primitives"][0]["attributes"]["POSITION"]]
        view = doc["bufferViews"][a["bufferView"]]
        if (a["count"], a["componentType"], view.get("byteStride",12)) != (7020,5126,12):
            raise ValueError("Expected the fitted 38 by 161 scalp and bun")
        stream.seek(28 + size + view.get("byteOffset",0) + a.get("byteOffset",0) + 36*161*12)
        data = [(x,y-1.643,z+.027) for x,y,z in struct.iter_unpack("<fff",stream.read(322*12))]

    def sample(u):
        i = int(u)
        def point(j):
            return [a+(b-a)*(u-i) for a,b in zip(data[j],data[j+1])]
        edge = point(i+161)
        across = unit([b-a for a,b in zip(edge,point(i))])
        return edge, across, unit([edge[0]*1.34,edge[1],edge[2]])

    # Coarse locks follow the side part. Shorter, finer hairs spread the
    # visible edge over a few millimetres of skin, especially at the temples.
    rng = random.Random(48771)
    r = rng.uniform
    for group in range(260):
        # At the part the first locks turn in opposite directions. A few
        # short strands cross the separation before joining their neighbors.
        part = group >= 215
        u = r(83.3,89.1) if part else r(48.25,111.75)
        d = 1 if u > 86.45 else -1
        if part and rng.random() < .18:
            d = -d
        temple = smooth((abs(u-80)-21)/7)
        reach = r(2.1,6.4)*(1-.71*temple)
        root = r(.003,.0091)+.0012*sin(u*1.28)
        for k in range(rng.randint(3,6)):
            start = u + r(-.32,.32)
            spread = reach*r(.71,1.23)
            fall = root + r(-.0018,.0015)
            rise = r(.004,.012)
            lift = r(.0037,.0076) if part else r(.002,.0053)
            wave = r(.00015,.00075)
            phase = r(0,2*pi)
            points = []
            for j in range(10):
                t = j/9
                p, up, n = sample(start+d*spread*t)
                h = rise*t - fall + wave*sin(t*5+phase)
                depth = -.00051 + lift*smooth(t/.37) + .0039*sin(t*pi) - h*h/.19
                points.append(vec(*(p[i] + up[i]*h + n[i]*depth for i in range(3))))
            yield dict(points=points, width=round(r(.000091,.000248),6), column=6+k%2,
                       origin=ROOT, response=0, roll=round(r(-.37,.37),4), taper=.93)


def seat_roots(guides):
    for g in guides:
        x,y,z = g['points'][0]
        if 'origin' in g or z < .031 or y < .009 or g['width'] < .003:
            continue
        # A broad card must emerge through the head rather than start with
        # an exposed rectangular end. An explicit origin marks a seated root.
        g['origin'] = ROOT
        if z > .042 and y < .063:
            g['width'] = round(g['width']*.77,6)
            g['column'] = max(3,g['column'])
        for i, depth in enumerate((.0036,.00145,.00042)):
            p = g['points'][i]
            n = unit(p)
            g['points'][i] = vec(*(a-depth*b for a,b in zip(p,n)))


def escapes():
    rng=random.Random(57914)
    for j in range(22):
        angle=-pi/2+rng.uniform(-1.4,1.4)
        length=rng.uniform(.013,.039)
        twist=rng.uniform(-1.35,1.35)
        phase=rng.uniform(0,2*pi)
        pts=[]
        for i in range(14):
            t=i/13
            q=angle+twist*(t-.25)
            lift=.029+.019*smooth(t/.47)
            fall=smooth((t-.32)/.68)
            pts.append(vec(.008+lift*cos(q)+.0028*sin(7*t+phase)*t,
                           .058+lift*sin(q)-length*fall,
                           -.118-.023*sin(pi*t)-.014*fall))
        yield dict(points=pts,width=round(rng.uniform(.00013,.00034),6),column=7,
                   origin=BUN,response=round(rng.uniform(.43,.69),4),pinned=.54,taper=.977)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--source',type=Path,default=Path(__file__).resolve().parents[2]/'Art/Models/Mara')
    ap.add_argument('--output',type=Path,required=True)
    ap.add_argument('--check',action='store_true')
    args = ap.parse_args()
    fixed, loose, silk = tied_hair()
    args.output.mkdir(parents=True,exist_ok=True)
    for layer, added in [('Crown',fixed),('Tendrils',loose),('Silk',silk),('Flyaway',list(escapes()))]:
        filename = layer+'.groom.json'
        source = args.source/filename
        data = json.loads(source.read_bytes())
        # The original scalp guides use the asset-wide origin. The tied
        # section and feathered nape each supply a local radial origin.
        guides = [g for g in data['guides'] if 'origin' not in g]
        if layer == 'Crown':
            guides = [g for g in data['guides'] if tuple(g.get('origin',ROOT)) == ROOT]
            feather_nape(guides)
            seat_roots(guides)
            silk.extend(nape(guides))
            silk.extend(front_edge(args.source / "Mara.glb"))
        if layer in ('Silk','Flyaway'):
            guides = [g for g in guides if min(p[2] for p in g['points']) >= -.137]
        data['guides'] = guides+added
        encoded = (json.dumps(data,separators=(',',':'))+'\n').encode()
        with (args.output/filename).open('xb') as f:
            f.write(encoded)
        print(layer,len(guides),'+',len(added))
        if args.check and source.read_bytes() != encoded:
            raise SystemExit('Groom does not match '+filename)


if __name__ == '__main__':
    main()
