"""Turn the knitted scarf over the raised collar and into the simulated tail."""
from atelier import *

# The exit edge shares a straight stitch line and Spine2 weights with the
# cloth driver. Parameters are metres in the actor's neutral bind frame.
def scarf_return(T, m):
    seam = np.array([-.0475, 1.471, -.216])
    across = np.array([-np.cos(.378), 0., np.sin(.378)])
    throat = np.array([
        [-.019,1.474,-.094],[-.023,1.507,-.106],[-.027,1.533,-.124],
        [-.032,1.544,-.141],[-.038,1.537,-.16],[-.043,1.518,-.184],
        [-.045,1.494,-.202],seam])
    chord = np.r_[0,np.cumsum(norm(np.diff(throat, axis=0)))]
    curve = CubicSpline(chord/chord[-1], throat)
    def fabric(u,t,inside=0):
        u,t=np.broadcast_arrays(u,t)
        tangent=N(curve(t,1))
        normal=N(np.cross(tangent,across))
        fold=(.0027*np.sin(3*pi*u+.43*t)+.00131*np.cos(6*pi*u-.3*t))
        fold-=.0018*np.sin(1.8*pi*u+.7*t)
        lift=(.0055*(1-4*u*u)+fold)*bath(t)**.8
        # Come out over the back and relax into the top row of the scarf.
        lift+=.0012*ridge(t,.925,.038)+.00062*gauss(abs(u),.474,.027)
        width=.108-.028*np.sin(t*pi)**2+.004*np.sin(2*t*pi)
        p=curve(t)+across*(u*width)[...,None]+normal*(lift+inside)[...,None]
        p[...,2]+=(.021*u*u-.0056*u)*np.sin(t*pi)**2
        return p
    u,t=axisSamples(47,34,(-.5,.5))
    uv=uv2(u+.5,-(1-t)*.521)
    T.grid(m['knit'],fabric(u,t),uv,40,True)
    T.grid(m['welt'],fabric(u,t,-.0039),uv,40)
    for side in [-.5,.5]:
        v=np.linspace(0,1,60)
        T.pipe(m['knit'],fabric(side,v,-.0016),.0026,40,8)
    # Knit binding covers the attachment line on both sides of the turnover.
    u=np.linspace(-.5,.5,57)
    T.pipe(m['welt'],fabric(u,1,-.00042),.00173,40,10)
    T.pipe(m['knit'],fabric(u,.982,.00024),.00111,40,9)
