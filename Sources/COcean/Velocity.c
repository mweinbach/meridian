#include "Field.h"

// Face-centred transport. Reconstruct the two other components at that
// face and trace a characteristic no farther than one cell per substep.
static inline Vec at_face(const MOCell *s,int i,int sy,int sz,int axis){
    int j=i+(axis==0?1:axis==1?sy:sz);
    return vec(axis==0?s[i].v.x:.25f*(s[i].v.x+s[i-1].v.x+s[j].v.x+s[j-1].v.x),
               axis==1?s[i].v.y:.25f*(s[i].v.y+s[i-sy].v.y+s[j].v.y+s[j-sy].v.y),
               axis==2?s[i].v.z:.25f*(s[i].v.z+s[i-sz].v.z+s[j].v.z+s[j-sz].v.z));
}

static inline float sample(const MOCell *s,const Vec *v,int i,int sy,int sz,Vec r,int axis){
    const int a=r.x>=0?1:-1,b=r.y>=0?sy:-sy,c=r.z>=0?sz:-sz;
    const float x=fminf(1,fabsf(r.x)),y=fminf(1,fabsf(r.y)),z=fminf(1,fabsf(r.z));
    #define VALUE(j) comp(v ? v[(j)] : s[(j)].v,axis)
    float f=blend(blend(VALUE(i),VALUE(i+a),x),blend(VALUE(i+b),VALUE(i+b+a),x),y);
    i+=c;
    float h=blend(blend(VALUE(i),VALUE(i+a),x),blend(VALUE(i+b),VALUE(i+b+a),x),y);
    #undef VALUE
    return blend(f,h,z);
}

static inline float correct(const MOCell *s,const Vec *predictor,int i,int sy,int sz,int axis,float courant){
    float p=comp(predictor[i],axis),v=comp(s[i].v,axis);
    Vec r=mul(at_face(s,i,sy,sz,axis),courant);
    float reverse=sample(NULL,predictor,i,sy,sz,r,axis);
    // Limit the reverse pass to actual donor extrema. At a solid edge
    // this can fall back to the bounded first-order predictor.
    float m=v,M=v;
    int a=r.x>0?-1:1,b=r.y>0?-sy:sy,c=r.z>0?-sz:sz;
    #define GATHER(k) {float f=comp(s[i+(k)].v,axis);m=fminf(f,m);M=fmaxf(f,M);}
    GATHER(a);GATHER(b);GATHER(c);GATHER(a+b);GATHER(a+c);GATHER(b+c);GATHER(a+b+c);
    #undef GATHER
    return clamp(p+.5f*(v-reverse),m,M);
}

// Backward Euler on the local viscous drag against neighbouring liquid.
// Finite-volume eddy diffusion uses a strain-dependent mixing length.
static inline Vec diffuse(const MOCell *s,int i,int sy,int sz,float ratio) {
    Vec a=add(s[i-1].v,s[i+1].v),b=add(s[i-sy].v,s[i+sy].v),c=add(s[i-sz].v,s[i+sz].v);
    return mul(sub(add(add(a,b),c),mul(s[i].v,6)),ratio/(1+6*ratio));
}

void mo_advect_velocity(MOScratch *w,MOGrid g,MOCell *s,const MOBed *base,
                        const MOMaterial *materials,int materialCount,float dt,MOStatistics *stats){
    int sy=plane(g),sz=g.nx+2;
    float h=dt/g.dx,nu=g.viscosity/g.density;
    Vec *p=w->predictor;
    FOR_CELLS(g,i){
        if(w->type[i]==SOLID || (s[i].water<=0&&s[i+1].water<=0&&s[i+sy].water<=0&&s[i+sz].water<=0)){
            p[i]=s[i].v;continue;
        }
        Vec px=mul(at_face(s,i,sy,sz,0),-h);
        Vec py=mul(at_face(s,i,sy,sz,1),-h);
        Vec pz=mul(at_face(s,i,sy,sz,2),-h);
        p[i]=vec(sample(s,NULL,i,sy,sz,px,0),sample(s,NULL,i,sy,sz,py,1),sample(s,NULL,i,sy,sz,pz,2));
    }
    const float stress=0.00135f*g.airDensity/g.density*h;
    FOR_CELLS(g,i){
        if(w->type[i]==SOLID || (s[i].water<=0&&s[i+1].water<=0&&s[i+sy].water<=0&&s[i+sz].water<=0)){
            w->next[i]=vec(0,0,0);continue;
        }
        Vec u=p[i];
        // The reverse characteristic is unreliable at a thin sheet,
        // where it may originate in extrapolated air rather than water.
        if(w->alpha[i]>.5f){
            Vec high=vec(correct(s,p,i,sy,sz,0,h),correct(s,p,i,sy,sz,1,h),correct(s,p,i,sy,sz,2,h));
            float fill=fminf(w->alpha[i],fminf(w->alpha[i+sy],fminf(w->alpha[i+1],w->alpha[i+sz])));
            u=mix(u,high,.17f+.83f*fill);
        }
        Vec dx=sub(s[i+1].v,s[i-1].v),dy=sub(s[i+sy].v,s[i-sy].v),dz=sub(s[i+sz].v,s[i-sz].v);
        float strain=2*(dx.x*dx.x+dy.y*dy.y+dz.z*dz.z)+(dy.x+dx.y)*(dy.x+dx.y)
                   +(dz.x+dx.z)*(dz.x+dx.z)+(dz.y+dy.z)*(dz.y+dy.z);
        float turbulent=.5f*.18f*.18f*sqrtf(strain);
        float ratio=(nu/g.dx+turbulent)*h;
        if(ratio>0)u=add(u,diffuse(s,i,sy,sz,ratio));
        // Interfacial shear over the topmost wetted part of the column.
        float skin=fmaxf(0,w->alpha[i]-w->alpha[i+sy]);
        if(skin>0 && w->type[i+sy]!=SOLID && (g.windX!=0||g.windZ!=0)){
            Vec relative=vec(g.windX-u.x,0,g.windZ-u.z);
            Vec impulse=mul(relative,fminf(.5f,skin*stress*norm(relative)));
            stats->windWork+=g.density*g.dx*g.dx*g.dx*dot(impulse,add(u,mul(impulse,.5f)));
            u=add(u,impulse);
        }
        // Tangential boundary resistance. No pressure loss without a
        // wetted wall. Use the boundary's material for the bed stress.
        if(w->alpha[i]>0){
            int offsets[3]={1,sy,sz};
            Vec wall=vec(0,0,0);
            for(int a=0;a<3;a++){
                float drag=0;
                for(int j=-1;j<=1;j+=2){
                    int k=i+j*offsets[a];
                    if(base[k].capacity>=1)continue;
                    int id=base[k].owner;
                    if(id<0||id>=materialCount)id=0;
                    float scale=materials[id].roughness/g.dx;
                    float cf=.0025f+.026f*materials[id].friction+.10f*sqrtf(fmaxf(0,scale));
                    drag+=cf*(1-base[k].capacity);
                }
                setcomp(&wall,a,drag);
            }
            if(wall.x+wall.y+wall.z>0){
                float d=norm(u)*h;
                Vec den=vec(1+d*(wall.y+wall.z),1+d*(wall.x+wall.z),1+d*(wall.x+wall.y));
                Vec next=vec(u.x/den.x,u.y/den.y,u.z/den.z);
                stats->wallLoss+=.5f*g.density*g.dx*g.dx*g.dx*s[i].water*(dot(u,u)-dot(next,next));
                u=next;
            }
        }
        float mask=w->blend[cell(g,x,0,z)-sy];
        if(mask>0)u=mix(u,w->forcing[i].v,mask>=1?1:1-expf(-6*dt*mask));
        u.y-=dt*g.gravity;
        w->next[i]=u;
    }
}
