#include "Field.h"

// Volume of the intersection of a plane n.x <= d with the unit cube.
// The positive coefficients include any compression of the source box.
// Symmetry about its centre avoids cancellation at high fill fractions.
static inline float cube(float x){x=fmaxf(x,0);return x*x*x;}
static inline float slice_volume(Vec n,float d){
    float a=fabsf(n.x),b=fabsf(n.y),c=fabsf(n.z);
    float sum=a+b+c;
    if(d<=0)return 0;
    if(d>=sum)return 1;
    int high=2*d>sum;
    if(high)d=sum-d;
    if(a<b){float t=a;a=b;b=t;}
    if(b<c){float t=b;b=c;c=t;}
    if(a<b){float t=a;a=b;b=t;}
    float f;
    if(a>=d+b+c) f=(d-.5f*(b+c))/a;
    else if(b<1e-5f) f=d/a;
    else if(c<1e-5f){
        d=fmaxf(0,d-.5f*c);
        float u=fmaxf(0,d-a),v=fmaxf(0,d-b);
        f=(d*d-u*u-v*v)/(2*a*b);
    } else {
        f=(cube(d)-cube(d-a)-cube(d-b)-cube(d-c)+cube(d-b-c))/(6*a*b*c);
    }
    return sat(high?1-f:f);
}
static inline float slope(float *a,uint8_t *type,int i,int step){
    float l=type[i-step]==SOLID?a[i]:a[i-step];
    float h=type[i+step]==SOLID?a[i]:a[i+step];
    return l-h;
}
static inline Cut reconstruct(MOScratch *w,int i,int sy,int sz){
    float f=w->alpha[i];
    Cut plane={0};
    if(f<=.0001f||f>=.9999f)return plane;
    Vec n=vec(slope(w->alpha,w->type,i,1),slope(w->alpha,w->type,i,sy),
              slope(w->alpha,w->type,i,sz));
    float sum=fabsf(n.x)+fabsf(n.y)+fabsf(n.z);
    if(sum<.001f)return plane;
    plane.n=mul(n,1/sum);
    float a=0,b=1;
    for(int j=0;j<11;j++){
        float mid=.5f*(a+b);
        if(slice_volume(plane.n,mid)<f)a=mid;else b=mid;
    }
    plane.offset=.5f*(a+b);
    return plane;
}
static inline float outgoing(MOScratch *w,int i,int axis,float delta,float aperture){
    if(delta==0||aperture<=0)return 0;
    float f=w->alpha[i];
    if(f>0.0001f&&f<.9999f){
        Cut cut=w->cuts[i];
        if(cut.offset>0){
            float side=comp(cut.n,axis);
            float span=fminf(1,fabsf(delta));
            float d=cut.offset-(side*delta>0?fabsf(side)*(1-span):0);
            setcomp(&cut.n,axis,span*side);
            f=slice_volume(cut.n,d);
        }
    }
    return delta*aperture*f;
}

// The upper and lower cell use the same signed face flux, including
// entrained foam. Outgoing transfers are bounded as a group.
static inline void move(MOScratch *w,MOCell *s,int a,int b,float flux){
    if(flux==0)return;
    int donor=flux>0?a:b;
    float v=flux*w->air[donor];
    w->nextWater[a]-=v;w->nextWater[b]+=v;
    float air=v*s[donor].foam;
    w->foamMass[a]-=air;w->foamMass[b]+=air;
}

void mo_transport(MOScratch *w,MOGrid g,MOCell *s,float dt,MOStatistics *stats){
    int sy=plane(g),sz=g.nx+2;
    float ratio=dt/g.dx, peak=0;
    double voxel=(double)g.dx*g.dx*g.dx;
    FOR_CELLS(g,i){
        w->cuts[i]=reconstruct(w,i,sy,sz);
        w->nextWater[i]=s[i].water;
        w->foamMass[i]=s[i].water*s[i].foam;
    }
    FOR_CELLS(g,i){
        Vec d=mul(s[i].v,ratio), a=w->geometry[i].open;
        peak=fmaxf(peak,fmaxf(fabsf(d.x),fmaxf(fabsf(d.y),fabsf(d.z))));
        w->flux[i]=vec(outgoing(w,i+(d.x<0),0,d.x,a.x),
                       outgoing(w,i+(d.y<0?sy:0),1,d.y,a.y),
                       outgoing(w,i+(d.z<0?sz:0),2,d.z,a.z));
    }
    stats->peakCourant=fmaxf(stats->peakCourant,peak);
    FOR_CELLS(g,i){
        Vec q=w->flux[i];
        float amount=fmaxf(q.x,0)+fmaxf(q.y,0)+fmaxf(q.z,0)
                    -fminf(w->flux[i-1].x,0)-fminf(w->flux[i-sy].y,0)-fminf(w->flux[i-sz].z,0);
        w->air[i]=amount>s[i].water?s[i].water/amount:1;
    }
    FOR_CELLS(g,i){
        Vec q=w->flux[i];
        move(w,s,i,i+1,q.x);move(w,s,i,i+sy,q.y);move(w,s,i,i+sz,q.z);
    }
    // Finite pressure iterations and unsplit corner sweeps can leave a
    // small overfill. Move excess through connected wet cells to the
    // interface. Do not flatten the column or fill a dry gap under a lip.
    FOR_CELLS(g,i){
        float cap=w->geometry[i].capacity;
        float excess=w->nextWater[i]-cap;
        if(excess<=0)continue;
        float foam=w->foamMass[i]/w->nextWater[i];
        const int dir[6]={sy,1,-1,sz,-sz,-sy};
        for(int d=0;d<6 && excess>0;d++){
            int j=i+dir[d];
            float transfer=fminf(excess,w->geometry[j].capacity-w->nextWater[j]);
            if(transfer<=0)continue;
            w->nextWater[j]+=transfer;w->foamMass[j]+=transfer*foam;
            w->nextWater[i]-=transfer;w->foamMass[i]-=transfer*foam;
            excess-=transfer;
        }
        if(excess>0){
            int j=i+sy;
            while(j<=i+(g.ny-1-y)*sy && w->geometry[j].capacity>0){
                float a=fminf(excess,w->geometry[j].capacity-w->nextWater[j]);
                if(a>0){
                    w->nextWater[j]+=a;w->foamMass[j]+=a*foam;
                    w->nextWater[i]-=a;w->foamMass[i]-=a*foam;excess-=a;
                    if(excess<=0)break;
                }
                j+=sy;
            }
        }
    }
    double remaining=0;
    FOR_CELLS(g,i){
        float cap=w->geometry[i].capacity;
        float actual=clamp(w->nextWater[i],0,cap);
        remaining+=w->nextWater[i]-actual;
        s[i].capacity=cap;s[i].water=actual;
        s[i].foam=actual>1e-6f?sat(w->foamMass[i]/actual):0;
    }
    // Unplaced material can occur below a moving hull or a solid roof.
    // Share the residual over free surface cells, retaining both sheets
    // of an overturned wave. Count any unresolved volume explicitly.
    if(fabs(remaining)>1e-7){
        double space=0;
        FOR_CELLS(g,i){
            if(s[i].water>.00001f&&s[i].water<s[i].capacity-.00001f)
                space+=remaining>0?s[i].capacity-s[i].water:s[i].water;
        }
        float frac=space>0?fmin(1,fabs(remaining)/space):0;
        double applied=0;
        FOR_CELLS(g,i){
            if(s[i].water>.00001f&&s[i].water<s[i].capacity-.00001f){
                float prev=s[i].water;
                s[i].water+=frac*(remaining>0?s[i].capacity-prev:-prev);
                applied+=s[i].water-prev;
            }
        }
        remaining-=applied;
    }
    stats->roundoffVolume+=remaining*voxel;
    if(g.sponge>0){
        FOR_CELLS(g,i){
            float weight=w->blend[cell(g,x,0,z)-sy];
            if(weight<=0)continue;
            float amount=weight>=1?1:1-expf(-5*weight*dt);
            float old=s[i].water;
            s[i].water=blend(old,w->forcing[i].fill*s[i].capacity,amount);
            s[i].foam*=1-amount;
            stats->boundaryVolume+=(s[i].water-old)*voxel;
        }
    }
}
