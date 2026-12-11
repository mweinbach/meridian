from geo import *
from atelier import *
from scipy.interpolate import RectBivariateSpline
from scipy.ndimage import gaussian_filter

CENTER=v3(0,1.643,-.027)
PART=.243
BUN=v3(.008,1.701,-.145)
def rot(a,b):return stack(np.sin(a)*np.sin(b),np.cos(b),np.cos(a)*np.sin(b))
def angles(p):
    d=N(np.asarray(p)-CENTER)
    return np.arctan2(d[...,0],d[...,2]),np.arccos(d[...,1].clip(-1,1))
@lru_cache(None)
def head_map():
    # Ray intersection on the measured scalp, parameterized by longitude
    # around Y and polar distance from the crown.
    g=Source(raw/'vitruvian_head.glb')
    attrs,faces=g.data_for(6);p=attrs['POSITION'];rel=p-CENTER
    pts=rel[faces]
    m=pts.transpose(0,2,1);keep=abs(np.linalg.det(m))>1e-12
    m=m[keep];pts=pts[keep]
    inv=np.linalg.inv(m)
    tree=cKDTree(unit(pts.mean(1)))
    aa=np.linspace(-pi,pi,161);bb=np.linspace(0,2.77,129)
    a,b=np.meshgrid(aa,bb)
    v=rot(a,b).reshape(-1,3)
    result=[]
    for i in range(0,len(v),512):
        sample=v[i:i+512]
        idx=tree.query(sample,k=36)[1]
        w=np.einsum('nkij,nj->nki',inv[idx],sample)
        scale=w.sum(-1)
        distance=np.where((w.min(-1)>-1e-4)&(scale>6),1/np.maximum(.00001,scale),100.)
        d=distance.min(1)
        fallback=1/norm(sample/[.078,.103,.1])
        choose=(d<.056)|(d>.14)
        d[choose]=fallback[choose]
        result.append(d)
    radius=np.concatenate(result).reshape(a.shape)
    # Ears and ear canals must not imprint themselves onto the hair silhouette.
    temporal=smooth(1.02,1.43,abs(a))*smooth(1.97,1.64,abs(a))*smooth(1.43,1.69,b)
    radius=mix(radius,np.minimum(radius,.077-.008*smooth(1.69,2.21,b)),temporal)
    r=gaussian_filter(radius,.96,mode=('nearest','wrap'))
    return RectBivariateSpline(bb,aa,r)
def on(a,b,off=0):
    a,b=np.broadcast_arrays(a,b)
    a=(a+pi)%(2*pi)-pi
    dist=head_map().ev(b,a)+off
    return CENTER+rot(a,b)*dist[...,None]
def wrap(p,off=0):return on(*angles(p),off)
def line(a):
    k=(a+pi)%(2*pi)-pi
    theta=[0,.095,.244,.418,.589,.69,.823,.928,1.036,1.108,1.172,1.214,1.268,1.337,1.487,1.62,1.721,1.816,1.986,2.198,2.508,2.911,pi]
    height=[1.6967,1.6988,1.7002,1.695,1.69,1.682,1.673,1.67,1.658,1.649,1.635,1.611,1.624,1.641,1.644,1.641,1.635,1.604,1.577,1.564,1.559,1.556,1.558]
    y=PchipInterpolator(theta,height)(abs(k))
    y+=.0012*np.sin(9*k+.48)+.00085*np.sin(22*k)+np.sin(k*41)*.00037
    b=np.arccos(((y-CENTER[1])/.098).clip(-1,1))
    for i in range(5):
        diff=on(k,b)[...,1]-y
        b=np.clip(b+diff/.096,.4,2.653)
    return b
def hairline(actor):
    e=actor.e
    # A backing layer just under the individual locks prevents bright skin
    # from shining through the central mass at coarse mip levels.
    mat=e.material('Roots | deep chestnut',(.009,.0037,.0024),.765)
    a,t=axisSamples(38,161,(-pi,pi),(.00012,1))
    # Keep the underlayer clear of the wisps behind the ear and at the nape.
    back=smooth(1.64,1.93,abs(a))
    margin=.039+back*(.078+.031*np.cos(a*9)+.015*np.cos(a*27))
    b=(line(a[0])-margin)*t
    lift=(.00134+.00083*np.sin(3.14159*t))*(1-smooth(.908,1,t))-.00032
    lift+=gauss(t,.975,.016)*.00085
    lift-=back*.0046*smooth(.83,1,t)
    p=on(a,b,lift)
    # Leave a natural narrow part at the frontal scalp.
    gap=(p[...,0]-.0188-.063*(p[...,2]-.023))
    v=np.exp(-np.square(gap/.0021))*smooth(-.074,-.011,p[...,2])
    p-=N(p-CENTER)*(.00245*v[...,None])
    q=Tailor(actor)
    q.grid(mat,p,uv2(a,t),0,True)
    a,t=axisSamples(22,41,(-pi,pi),(.004,pi-.004))
    u=BUN+stack(.039*np.sin(t)*np.sin(a),.036*np.cos(t),.035*np.sin(t)*np.cos(a))
    q.grid(mat,u,uv2(a,t),0,True)
    q.complete('Mara | Roots')

if __name__=='__main__':
    for a in np.arange(0,3.15,.15):
        b=line(a);print(f'{a:.2f} {b:.2f}',(on(a,b)*1000).round(1))
    print('back of head',np.round(on(pi,np.arange(.2,2.45,.16))*1000,1))
