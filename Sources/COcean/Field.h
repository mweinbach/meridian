#ifndef MERIDIAN_OCEAN_FIELD_H
#define MERIDIAN_OCEAN_FIELD_H
#include "COcean.h"
#include <math.h>
#include <string.h>
#include <stdlib.h>
#include <float.h>

typedef MOVector Vec;
static inline Vec vec(float x,float y,float z){ return (Vec){x,y,z}; }
static inline Vec add(Vec a,Vec b){ return vec(a.x+b.x,a.y+b.y,a.z+b.z); }
static inline Vec sub(Vec a,Vec b){ return vec(a.x-b.x,a.y-b.y,a.z-b.z); }
static inline Vec mul(Vec a,float b){ return vec(a.x*b,a.y*b,a.z*b); }
static inline Vec had(Vec a,Vec b){ return vec(a.x*b.x,a.y*b.y,a.z*b.z); }
static inline float dot(Vec a,Vec b){ return a.x*b.x+a.y*b.y+a.z*b.z; }
static inline Vec cross(Vec a,Vec b){ return vec(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x); }
static inline float norm(Vec a){ return sqrtf(dot(a,a)); }
static inline Vec unit(Vec a){ return mul(a,1.f/fmaxf(1e-10f,norm(a))); }
static inline float clamp(float a,float lo,float hi){ return fminf(hi,fmaxf(lo,a)); }
static inline float sat(float a){ return clamp(a,0,1); }
static inline float blend(float a,float b,float t){ return a+(b-a)*t; }
static inline Vec mix(Vec a,Vec b,float t){ return add(a,mul(sub(b,a),t)); }
static inline float smooth(float lo,float hi,float a){
    float t=sat((a-lo)/(hi-lo));return t*t*(3-2*t);
}
static inline float comp(Vec a,int k){ return k==0?a.x:k==1?a.y:a.z; }
static inline void setcomp(Vec *a,int k,float f){
    if(k==0)a->x=f;else if(k==1)a->y=f;else a->z=f;
}
static inline Vec to_local(const MOHull *b,Vec p){
    return vec(dot(b->axisX,p),dot(b->axisY,p),dot(b->axisZ,p));
}
static inline Vec to_world(const MOHull *b,Vec v){
    return add(add(mul(b->axisX,v.x),mul(b->axisY,v.y)),mul(b->axisZ,v.z));
}
static inline Vec inertia(const MOHull *b,Vec v){
    return to_world(b,had(b->inverseMoments,to_local(b,v)));
}
static inline int plane(MOGrid g){return (g.nx+2)*(g.nz+2);}
static inline int cell(MOGrid g,int x,int y,int z){
    return ((y+1)*(g.nz+2)+z+1)*(g.nx+2)+x+1;
}
static inline Vec position(MOGrid g,int x,int y,int z){
    return vec((x+.5f)*g.dx,(y+.5f-g.layers)*g.dx,(z+.5f)*g.dx);
}
static inline float alpha(MOCell c){return c.capacity>1e-6f?sat(c.water/c.capacity):0;}
static inline Vec flow(const MOCell *c,int i,int sy,int sz){
    return vec(.5f*(c[i-1].v.x+c[i].v.x),.5f*(c[i-sy].v.y+c[i].v.y),.5f*(c[i-sz].v.z+c[i].v.z));
}
#define FOR_CELLS(g,i) for(int y=0;y<(g).ny;y++) for(int z=0;z<(g).nz;z++) \
    for(int x=0,i=cell(g,0,y,z);x<(g).nx;x++,i++)

typedef struct {
    Vec open;
    float capacity;
    int32_t body, owner;
} Geometry;

// Coupling rows are sparse. Rigid generalized velocity and pressure are
// solved together only along faces intersecting a displacing member.
typedef struct {
    int32_t index, body;
    Vec area, arm, angular;
    float softness, hydro;
} RigidRow;
typedef struct { Vec velocity, omega; } Twist;
typedef struct {
    float fill, pressure;
    Vec v;
} Offshore;
typedef struct {
    Vec n;
    float offset;
} Cut;

struct MOScratch {
    Geometry *geometry;
    Vec *next, *predictor, *flux;
    float *q, *rhs, *alpha, *inverse, *air, *nextWater, *foamMass;
    Vec *weights;
    int *wet;
    uint8_t *type;
    Cut *cuts;
    Offshore *forcing;
    float *blend;
    RigidRow *rows;
    int rowCapacity;
    int rowCount, wetCount;
    Twist *motion;
    int bodies;
};

enum { DRY=0, LIQUID=1, SOLID=2, OUTLET=3 };
static inline int wet_type(int type){return type==LIQUID||type==OUTLET;}

void mo_geometry(MOScratch *w,MOGrid g,const MOBed *base,const MOHull *bodies,
                 int n,const MORing *rings,float elapsed);
void mo_force(MOScratch *w,MOGrid g,const MOWave *waves,int count,float elapsed,int initialize);
void mo_advect_velocity(MOScratch *w,MOGrid g,MOCell *s,const MOBed *base,
                        const MOMaterial *materials,int materialCount,float dt,MOStatistics *stats);
void mo_project(MOScratch *w,MOGrid g,MOCell *s,const MOBed *base,const MOHull *bodies,
                int n,float dt,MOReaction *reactions,MOStatistics *stats);
void mo_transport(MOScratch *w,MOGrid g,MOCell *s,float dt,MOStatistics *stats);
void mo_dissipate(MOScratch *w,MOGrid g,MOCell *s,const MOBed *bed,const MOHull *bodies,
                  const MOMaterial *materials,int count,float dt,MOImpact *impacts,
                  MOReaction *reactions,MOStatistics *stats);
#endif
