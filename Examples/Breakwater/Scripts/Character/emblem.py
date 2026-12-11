from tailoring import *
def badge(T,m):
    e=T.e
    midnight=e.material('Service patch | indigo wool',(.013,.025,.044),.93,kind='fabric')
    linen=e.material('Service patch | ivory thread',(.57,.524,.388),.8,kind='fabric')
    gold=e.material('Service patch | saffron thread',(.661,.284,.028),.72,kind='fabric')
    def fit(x,y,lift):
        a=.5423+x/.16
        return coat_shell(a,1.217+y-.006*(a-.54),.0048+lift)
    a,t=axisSamples(8,57,(0,2*pi),(.002,.0338))
    x,y=np.sin(a)*t,np.cos(a)*t
    p=fit(x,y,0)
    T.grid(midnight,p,uv2(x,y),torso)
    a=np.linspace(0,2*pi,65)
    for r,w,c in [(.0336,.0017,midnight),(.0314,.00078,gold),(.0297,.00048,linen)]:
        T.pipe(c,fit(r*np.sin(a),r*np.cos(a),.00092),w,torso)
    def path(c,xy,d=.00064):
        xy=vec(xy)*.001
        line=fit(xy[:,0],xy[:,1],.0012)
        T.pipe(c,line,d,torso,5)
    def solid(c,l,r,b,t):
        x,y=axisSamples(5,6,(0,1),(b,t))
        u=(x-.5)*mix(l,r,(y-b)/(t-b))
        T.grid(c,fit(u*.001,y*.001,.00109),uv2(u,y),torso)
    solid(linen,11.8,6.7,-11.5,7)
    solid(gold,8,8,8,13.1)
    solid(linen,13,.62,13.4,18.3)
    path(gold,[[0,18],[0,21.3]],.00085)
    path(linen,[[-5.9,7.1],[6.1,7.1]],.001)
    for s in [1,-1]:
        for j in [0,1,2]:
            path(gold,[[s*7.4,10+j*.75],[s*(21-j*1.7),6.7+j*4.28]],.00079)
    for j in range(3):
        x=np.linspace(-20+j*2.15,20-j*2.15,28)
        points=np.column_stack([x,-12-j*4.1+1.09*np.sin(x*.41+j*.22)])
        path(linen,points,.00082)
