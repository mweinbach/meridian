#include "Field.h"

// Signed distance to a volume of revolution, including the end disks.
// Profile samples are in mesh coordinates, with axial scale applied here.
static float hull_distance(const MOHull *b,const MORing *rings,Vec p){
    if(b->sphere) return norm(p)-b->half.x;
    if(b->ringCount>=2){
        float radial=fminf(b->half.x,b->half.z);
        float r=hypotf(p.x/b->half.x,p.z/b->half.z)*radial;
        const MORing *prof=rings+b->ringStart;
        float d2=FLT_MAX;
        int parity=0;
        float ax=0,ay=prof[0].height*2*b->half.y;
        for(int k=0;k<=b->ringCount;k++){
            float bx=0,by=ay;
            if(k<b->ringCount){
                bx=prof[k].radius*2*radial;
                by=prof[k].height*2*b->half.y;
            }
            float dx=bx-ax,dy=by-ay;
            float t=sat(((r-ax)*dx+(p.y-ay)*dy)/fmaxf(1e-16f,dx*dx+dy*dy));
            float x=r-ax-t*dx,y=p.y-ay-t*dy;
            d2=fminf(d2,x*x+y*y);
            if((ay>p.y)!=(by>p.y) && r<ax+(p.y-ay)*dx/dy)parity^=1;
            ax=bx;ay=by;
        }
        return (parity?-1:1)*sqrtf(d2);
    }
    Vec d=vec(fabsf(p.x)-b->half.x,fabsf(p.y)-b->half.y,fabsf(p.z)-b->half.z);
    Vec exterior=vec(fmaxf(0,d.x),fmaxf(0,d.y),fmaxf(0,d.z));
    return norm(exterior)+fminf(0,fmaxf(d.x,fmaxf(d.y,d.z)));
}

static inline float aperture(Geometry a, Geometry b, float fixed){
    if(a.capacity<=0||b.capacity<=0)return 0;
    return fminf(fixed,.5f*(a.capacity+b.capacity));
}

void mo_geometry(MOScratch *w,MOGrid g,const MOBed *base,const MOHull *bodies,
                 int n,const MORing *rings,float elapsed){
    int sz=g.nx+2,sy=plane(g);
    Geometry *geo=w->geometry;
    FOR_CELLS(g,i){
        geo[i].capacity=base[i].capacity;
        geo[i].body=-1;geo[i].owner=base[i].owner;
    }
    for(int k=0;k<n;k++){
        const MOHull *b=bodies+k;
        float radius=norm(b->half)+1.5f*g.dx;
        Vec center=add(b->center,mul(b->linear,elapsed));
        int x0=(int)fmaxf(0,floorf((center.x-radius)/g.dx));
        int y0=(int)fmaxf(0,g.layers+floorf((center.y-radius)/g.dx));
        int z0=(int)fmaxf(0,floorf((center.z-radius)/g.dx));
        int x1=(int)fminf(g.nx,ceilf((center.x+radius)/g.dx));
        int y1=(int)fminf(g.ny,g.layers+ceilf((center.y+radius)/g.dx));
        int z1=(int)fminf(g.nz,ceilf((center.z+radius)/g.dx));
        for(int y=y0;y<y1;y++)for(int z=z0;z<z1;z++)for(int x=x0;x<x1;x++){
            int i=cell(g,x,y,z);
            if(base[i].capacity<=0)continue;
            Vec p=sub(position(g,x,y,z),center);
            if(elapsed>0)p=sub(p,mul(cross(b->angular,p),elapsed));
            Vec local=to_local(b,p);
            float fraction;
            if(!b->sphere&&b->ringCount<2){
                fraction=sat(.5f+(b->half.x-fabsf(local.x))/g.dx)
                        *sat(.5f+(b->half.y-fabsf(local.y))/g.dx)
                        *sat(.5f+(b->half.z-fabsf(local.z))/g.dx);
            }else fraction=sat(.5f-hull_distance(b,rings,local)/g.dx);
            fraction*=b->volumeScale;
            float capacity=base[i].capacity*(1-fraction);
            // Union of the assembly. A coating cannot displace the same
            // water as the shell under it a second time.
            if(capacity<geo[i].capacity){
                geo[i].capacity=capacity<1e-4f?0:capacity;
                geo[i].body=b->parent;geo[i].owner=b->owner;
            }
        }
    }
    FOR_CELLS(g,i){
        float a=base[i].capacity;
        geo[i].open=vec(aperture(geo[i],geo[i+1],fminf(a,base[i+1].capacity)),
                        aperture(geo[i],geo[i+sy],fminf(a,base[i+sy].capacity)),
                        aperture(geo[i],geo[i+sz],fminf(a,base[i+sz].capacity)));
    }
}

// Open seas are driven at the perimeter, never at a prescribed breaking
// position. Use the finite-depth eigenfunctions of the incident spectrum.
void mo_force(MOScratch *w,MOGrid g,const MOWave *waves,int count,float elapsed,int initialize){
    if(g.sponge==0&&!initialize)return;
    const int sy=plane(g);
    const float d=g.layers*g.dx;
    float kh[48], invK[48], orbital[48][128], vertical[48][128], load[48][128];
    for(int k=0;k<count;k++){
        const MOWave a=waves[k];
        float number=hypotf(a.kx,a.kz);
        kh[k]=number*d;invK[k]=1/number;
        // Exponential ratios avoid overflow for short waves in deep water.
        float reflected=expf(-2*kh[k]);
        for(int j=0;j<g.ny;j++){
            float y=fminf(0,(j+.5f-g.layers)*g.dx);
            float top=expf(number*y), bottom=expf(-number*(2*d+y));
            float denom=fmaxf(1e-7f,1-reflected);
            orbital[k][j]=(top+bottom)/denom*a.amplitude*a.omega*invK[k];
            load[k][j]=(top+bottom)/(1+reflected)*a.amplitude;
            y=fminf(0,(j+1-g.layers)*g.dx);
            vertical[k][j]=(expf(y*number)-expf(-number*(2*d+y)))/denom*a.amplitude*a.omega;
        }
    }
    for(int z=0;z<g.nz;z++)for(int x=0;x<g.nx;x++){
        int column=cell(g,x,0,z);
        int edge=x<g.nx-x-1?x:g.nx-x-1;
        edge=edge<z?edge:z;edge=edge<g.nz-z-1?edge:g.nz-z-1;
        w->blend[column-sy]=g.sponge>0?1-smooth(0,(float)g.sponge,(float)edge):0;
        if(!initialize&&edge>=g.sponge)continue;
        float eta=0,c[48],s[48],sx[48],sz[48];
        for(int k=0;k<count;k++){
            const MOWave a=waves[k];
            float phase=g.dx*((x+.5f)*a.kx+(z+.5f)*a.kz)+a.phase-elapsed*a.omega;
            float b=sinf(phase);
            s[k]=b+a.harmonic*(2*b*b-1);
            c[k]=cosf(phase)*(1+4*a.harmonic*b);
            sx[k]=sinf(phase+.5f*g.dx*a.kx);
            sz[k]=sinf(phase+.5f*g.dx*a.kz);
            eta+=a.amplitude*s[k];
        }
        for(int y=0,i=column;y<g.ny;y++,i+=sy){
            float f=sat(eta/g.dx+g.layers-y);
            Offshore u={.fill=f};
            if(y<=g.layers+1+eta/g.dx){
                float head=(g.layers-y-.5f)*g.dx;
                for(int k=0;k<count;k++){
                    float a=orbital[k][y];
                    u.v.x+=a*waves[k].kx*sx[k];
                    u.v.z+=a*waves[k].kz*sz[k];
                    u.v.y-=vertical[k][y]*c[k];
                    head+=load[k][y]*s[k];
                }
                u.pressure=g.gravity*fmaxf(0,head);
            }
            w->forcing[i]=u;
        }
    }
}
