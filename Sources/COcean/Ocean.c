#include "Field.h"

size_t mo_count(MOGrid g){return (size_t)plane(g)*(g.ny+2);}
MOScratch *mo_create(MOGrid g){
    size_t n=mo_count(g);
    MOScratch *w=calloc(1,sizeof(*w));
    if(!w)return NULL;
    #define MAKE(a,count) if(!(w->a=calloc((count),sizeof(*w->a)))){mo_destroy(w);return NULL;}
    MAKE(geometry,n);MAKE(predictor,n);MAKE(next,n);MAKE(flux,n);
    MAKE(q,n);MAKE(rhs,n);MAKE(alpha,n);MAKE(inverse,n);MAKE(air,n);
    MAKE(nextWater,n);MAKE(foamMass,n);MAKE(weights,n);MAKE(wet,n);
    MAKE(type,n);MAKE(cuts,n);MAKE(forcing,n);MAKE(blend,plane(g));
    #undef MAKE
    memset(w->type,SOLID,n);
    for(size_t i=0;i<n;i++)w->geometry[i].body=-1;
    return w;
}
void mo_destroy(MOScratch *w){
    if(!w)return;
    free(w->geometry);free(w->predictor);free(w->next);free(w->flux);
    free(w->q);free(w->rhs);free(w->alpha);free(w->inverse);free(w->air);
    free(w->nextWater);free(w->foamMass);free(w->weights);free(w->wet);
    free(w->type);free(w->cuts);free(w->forcing);free(w->blend);
    free(w->rows);free(w->motion);free(w);
}

void mo_initialize(MOScratch *w,MOGrid g,MOCell *s,const MOBed *bed,
                   const MOWave *waves,int count,const MOHull *bodies,int n,
                   const MORing *rings,int atRest){
    memset(s,0,mo_count(g)*sizeof(*s));
    mo_geometry(w,g,bed,bodies,n,rings,0);
    mo_force(w,g,waves,atRest?0:count,0,1);
    FOR_CELLS(g,i){
        s[i].capacity=w->geometry[i].capacity;
        Offshore f=w->forcing[i];
        s[i].water=f.fill*s[i].capacity;
        if(s[i].capacity>0){
            s[i].pressure=f.pressure;
            Vec a=w->geometry[i].open;
            s[i].v=vec(a.x>0?f.v.x:0,a.y>0?f.v.y:0,a.z>0?f.v.z:0);
        }
    }
}

void mo_advance(MOScratch *w,MOGrid g,MOCell *s,const MOBed *base,
                const MOWave *waves,int count,const MOHull *bodies,int n,
                const MORing *rings,const MOMaterial *materials,int nm,
                MOReaction *loads,MOImpact *hits,float dt,MOStatistics *stats){
    memset(stats,0,sizeof(*stats));
    if(n)memset(loads,0,n*sizeof(*loads));
    memset(hits,0,nm*sizeof(*hits));
    double voxel=(double)g.dx*g.dx*g.dx;
    float vmax=0;
    FOR_CELLS(g,i){
        stats->waterBefore+=s[i].water;
        vmax=fmaxf(vmax,dot(s[i].v,s[i].v));
    }
    stats->waterBefore*=voxel;
    for(int i=0;i<n;i++){
        float speed=norm(bodies[i].linear)+norm(bodies[i].angular)*norm(bodies[i].half);
        vmax=fmaxf(vmax,speed*speed);
    }
    float remaining=dt;
    while(remaining>1e-7f){
        int steps=(int)ceilf((sqrtf(vmax)+g.gravity*remaining)*remaining/(.53f*g.dx));
        if(steps<1)steps=1;
        if(steps>16-stats->substeps){steps=16-stats->substeps;stats->constrainedSteps++;}
        float h=remaining/steps;
        mo_geometry(w,g,base,bodies,n,rings,dt-remaining);
        mo_force(w,g,waves,count,dt-remaining+h,0);
        FOR_CELLS(g,i){
            float capacity=w->geometry[i].capacity;
            float a=alpha(s[i]);
            if(s[i].capacity==0&&capacity>0){
                int sy=plane(g),sz=g.nx+2;
                a=fmaxf(fmaxf(alpha(s[i+1]),alpha(s[i-1])),fmaxf(alpha(s[i+sz]),alpha(s[i-sz])));
                a=fmaxf(a,alpha(s[i+sy]));
            }
            w->alpha[i]=a;w->inverse[i]=0;
            if(capacity<=0)w->type[i]=SOLID;
            else if(a<.5f)w->type[i]=DRY;
            else if(g.sponge>0 && (x==0||z==0||x==g.nx-1||z==g.nz-1))w->type[i]=OUTLET;
            else w->type[i]=LIQUID;
        }
        mo_advect_velocity(w,g,s,base,materials,nm,h,stats);
        mo_project(w,g,s,base,bodies,n,h,loads,stats);
        mo_dissipate(w,g,s,base,bodies,materials,nm,h,hits,loads,stats);
        mo_transport(w,g,s,h,stats);
        stats->substeps++;
        remaining-=h;
        if(remaining>1e-7f){
            vmax=0;
            FOR_CELLS(g,i)vmax=fmaxf(vmax,dot(s[i].v,s[i].v));
        }
    }
    mo_moments(g,s,stats);
}

void mo_moments(MOGrid g,const MOCell *s,MOStatistics *stats){
    const int sy=plane(g),sz=g.nx+2;
    double voxel=(double)g.dx*g.dx*g.dx;
    float vmax=0;
    stats->wetCells=0;stats->surfaceCells=0;stats->isolatedCells=0;
    double mass=g.density*voxel;
    double energy=0,px=0,py=0,pz=0,total=0;
    FOR_CELLS(g,i){
        float c=s[i].water;
        if(c<=0)continue;
        if(c>=.5f*s[i].capacity)stats->wetCells++;
        Vec v=flow(s,i,sy,sz);
        total+=c;px+=c*v.x;py+=c*v.y;pz+=c*v.z;
        energy+=dot(v,v)*c;
        vmax=fmaxf(vmax,dot(v,v));
        if(c>.001f&&c<s[i].capacity-.001f)stats->surfaceCells++;
        if(c>.01f&&alpha(s[i+sy])<.02f&&alpha(s[i-sy])<.02f&&
           alpha(s[i-1])<.02f&&alpha(s[i+1])<.02f&&alpha(s[i-sz])<.02f&&alpha(s[i+sz])<.02f)
           stats->isolatedCells++;
    }
    stats->waterAfter=total*voxel;
    stats->kineticEnergy=.5*mass*energy;
    stats->momentum=vec((float)(mass*px),(float)(mass*py),(float)(mass*pz));
    stats->peakSpeed=sqrtf(vmax);
}

static void impact(MOImpact *hit,Vec p,Vec normal,float rho,float volume,float closing,float depth){
    float kick=rho*volume*closing;
    float work=.5f*kick*closing;
    hit->energy+=work;hit->volume+=volume;hit->impulse+=kick;
    hit->depthMoment+=work*depth;
    hit->moment=add(hit->moment,mul(p,work));
    hit->direction=add(hit->direction,mul(normal,work));
    hit->momentum=sub(hit->momentum,mul(normal,kick));
}

static inline float compression(const MOCell *s,int i,int sz){
    return s[i-1].v.x-s[i].v.x+s[i-sz].v.z-s[i].v.z;
}

// Dissipate unresolved shear between neighbouring velocities. The lost
// kinetic energy follows directly from the two masses before/after the
// exchange, with equal and opposite changes in their face momenta.
static float mix_face(MOCell *a,MOCell *b,int axis,float amount){
    float u=comp(a->v,axis),v=comp(b->v,axis);
    float change=(v-u)*amount;
    setcomp(&a->v,axis,u+change);setcomp(&b->v,axis,v-change);
    return amount*(1-amount)*(u-v)*(u-v);
}

void mo_dissipate(MOScratch *w,MOGrid g,MOCell *s,const MOBed *bed,const MOHull *bodies,
                  const MOMaterial *materials,int count,float dt,MOImpact *hits,
                  MOReaction *reactions,MOStatistics *stats){
    int sy=plane(g),sz=g.nx+2,offsets[3]={1,sy,sz};
    float scale=sqrtf(fmaxf(1e-8f,g.gravity*g.dx));
    float area=g.dx*g.dx;
    float cube=area*g.dx;
    float decay=expf(-dt*(.35f+sqrtf(fmaxf(g.gravity,0))*.31f));
    FOR_CELLS(g,i){
        if(w->type[i]==SOLID)continue;
        float fraction=w->alpha[i];
        if(fraction<=1e-5f)continue;
        s[i].foam*=decay;
        int surface=w->type[i+sy]==DRY||fraction<.99f||
            w->type[i+1]==DRY||w->type[i-1]==DRY||w->type[i+sz]==DRY||
            w->type[i-sz]==DRY||w->type[i-sy]==DRY;
        Vec p=position(g,x,y,z);
        if(surface&&g.gravity>0){
            // A steepening front compresses horizontally and throws
            // liquid upwards. The rate is local, independent of the clock.
            float squeeze=fmaxf(0,compression(s,i,sz));
            float overturn=w->type[i-sy]==DRY?1:0;
            float steep=fmaxf(fabsf(w->alpha[i-1]-w->alpha[i+1]),fabsf(w->alpha[i+sz]-w->alpha[i-sz]));
            float splash=fmaxf(overturn,smooth(.09f,.69f,squeeze/scale)*smooth(.23f,.89f,steep));
            float gravitySpeed=sqrtf(g.gravity*g.dx+g.tension/(g.density*g.dx));
            float strength=splash*smooth(.12f,.85f,norm(s[i].v)/gravitySpeed);
            stats->fluidArea+=fraction*area;
            if(strength>0){
                float exchange=fminf(.10f,.21f*strength*scale*dt/g.dx);
                float lost=0;
                for(int a=0;a<3;a++){
                    int j=i+offsets[(a+1)%3];
                    if(wet_type(w->type[j])&&comp(w->geometry[i].open,a)>.99f&&comp(w->geometry[j].open,a)>.99f)
                        lost+=mix_face(&s[i],&s[j],a,exchange);
                }
                float work=lost*cube*g.density;
                stats->turbulentLoss+=work;
                float fresh=1-expf(-strength*dt*(4+9*squeeze/g.dx));
                s[i].foam=blend(s[i].foam,1,fresh);
                if(work>0&&squeeze>0){
                    float speed=fmaxf(.15f,squeeze);
                    impact(hits,p,vec(0,1,0),g.density,2*work/(g.density*speed*speed),speed,.35f*g.dx);
                }
            }
        }
        if(fraction<.03f)continue;
        if(!surface&&w->type[i+sy]!=DRY&&w->alpha[i+sy]>.995f)continue;
        for(int a=0;a<3;a++)for(int sign=-1;sign<=1;sign+=2){
            int d=offsets[a]*sign,j=i+d,face=sign>0?i:j;
            if(bed[j].owner<0)continue;
            float weight=fmaxf(0,1-comp(w->geometry[face].open,a));
            if(weight<.02f)continue;
            int tag=w->geometry[j].owner;
            int b=w->geometry[j].body;
            if(b<0&&w->geometry[i].body>=0){b=w->geometry[i].body;tag=w->geometry[i].owner;}
            if(tag<0||tag>=count)continue;
            Vec outward=vec(0,0,0);setcomp(&outward,a,-sign);
            Vec point=sub(p,mul(outward,g.dx*.5f));
            Vec velocity=vec(0,0,0);
            if(b>=0)velocity=add(w->motion[b].velocity,cross(w->motion[b].omega,sub(point,bodies[b].center)));
            float incoming=comp(w->predictor[sign>0?i-d:i],a);
            if(a==1)incoming+=dt*g.gravity;
            float speed=sign*(incoming-comp(velocity,a));
            if(speed<=.003f)continue;
            float depth=fminf(g.dx,.5f*speed*speed/fmaxf(.0001f,g.gravity));
            float volume=g.dx*depth*dt*weight*speed*fraction;
            impact(hits+tag,point,outward,g.density,volume,speed,depth*.5f);
            float rough=materials[tag].roughness;
            float rate=weight*speed*dt/g.dx*(1+sqrtf(rough/g.dx))*(1-materials[tag].porosity);
            if(g.gravity>0)s[i].foam=blend(s[i].foam,1,sat(rate*speed/scale));
        }
    }
    (void)reactions;
}
