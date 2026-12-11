#include "Field.h"

static inline float face_weight(MOScratch *w,int i,int j,float a) {
    if(a<=0)return 0;
    if(w->type[i]==DRY || w->type[j]==DRY){
        if(w->type[i]==DRY && w->type[j]==DRY)return 0;
        // Distance from a wet centre to the pressure-release surface
        // in units of a cell. A full cell beside empty air gives 1/2.
        return a/clamp(w->alpha[i]+w->alpha[j]-.5f,.16f,1);
    }
    return a;
}

static inline float neighbour_sum(const Vec *k,const float *p,int i,int sy,int sz){
    return k[i].x*p[i+1]+k[i-1].x*p[i-1]+k[i].y*p[i+sy]+k[i-sy].y*p[i-sy]+
           k[i].z*p[i+sz]+k[i-sz].z*p[i-sz];
}

static inline float divergence(const Geometry *g,const Vec *v,int i,int sy,int sz){
    return dot(g[i].open,v[i]) - g[i-1].open.x*v[i-1].x
           - g[i-sy].open.y*v[i-sy].y - g[i-sz].open.z*v[i-sz].z;
}

static inline void apply(const RigidRow *r, Twist *motion,const MOHull *b,float impulse){
    motion->velocity=add(motion->velocity,mul(r->area,impulse*b->inverseMass));
    motion->omega=add(motion->omega,mul(r->angular,impulse));
}

static inline float solid_div(const RigidRow *r,Twist v){
    return dot(r->area,v.velocity)+dot(r->arm,v.omega);
}

static void add_row(MOScratch *w,int cellIndex,int body,Vec area,Vec point,const MOHull *b,float mass) {
    if(w->rowCount>=w->rowCapacity){
        w->rowCapacity=w->rowCapacity?w->rowCapacity*2:128;
        w->rows=realloc(w->rows,w->rowCapacity*sizeof(*w->rows));
    }
    RigidRow *row=&w->rows[w->rowCount++];
    row->index=cellIndex;row->body=body;row->area=area;
    row->hydro=0;
    // A lower centre of mass increases the restoring lever arm.
    Vec r=add(sub(point,b->center),mul(b->axisY,b->ballast));
    row->arm=cross(r,area);
    row->angular=inertia(b,row->arm);
    row->softness=mass*(dot(area,area)*b->inverseMass+dot(row->arm,row->angular));
}

// The pressure projection resolves the non-hydrostatic load. Integrate
// the constant-head term over the actual displaced volume. This avoids
// the half-cell buoyancy error of integrating pressure on a staircase.
static void hydrostatic(MOScratch *w,MOGrid g,const MOCell *s,const MOBed *base,
                        const MOHull *b,int id,float dt,MOReaction *load){
    float extent=norm(b->half)+2*g.dx;
    int x0=fmaxf(0,floorf((b->center.x-extent)/g.dx));
    int x1=fminf(g.nx,ceilf((b->center.x+extent)/g.dx));
    int z0=fmaxf(0,floorf((b->center.z-extent)/g.dx));
    int z1=fminf(g.nz,ceilf((b->center.z+extent)/g.dx));
    int sy=plane(g),sz=g.nx+2;
    float weight=0,head=0;
    Vec current=vec(0,0,0);
    for(int z=z0;z<z1;z++)for(int x=x0;x<x1;x++){
        Vec p=sub(position(g,x,0,z),b->center);
        float distance2=p.x*p.x+p.z*p.z;
        if(distance2>extent*extent)continue;
        for(int y=0,i=cell(g,x,0,z);y<g.ny-1;y++,i+=sy){
            if(!wet_type(w->type[i])||w->type[i+sy]!=DRY||w->geometry[i].capacity<.99f||
               w->geometry[i+sy].capacity<.99f)continue;
            float k=1/(g.dx*g.dx+distance2);
            head+=k*g.dx*(y-g.layers+w->alpha[i]+w->alpha[i+sy]);
            current=add(current,mul(flow(s,i,sy,sz),k));weight+=k;
            break;
        }
    }
    if(weight>0){head/=weight;current=mul(current,1/weight);}
    else head=-g.layers*g.dx;
    load->surface=head;
    float occupied=0,wet=0;
    Vec moment=vec(0,0,0);
    int y0=fmaxf(0,g.layers+floorf((b->center.y-extent)/g.dx));
    int y1=fminf(g.ny,g.layers+ceilf((b->center.y+extent)/g.dx));
    for(int y=y0;y<y1;y++)for(int z=z0;z<z1;z++)for(int x=x0;x<x1;x++){
        int i=cell(g,x,y,z);
        if(w->geometry[i].body!=id)continue;
        float solid=base[i].capacity-w->geometry[i].capacity;
        occupied+=solid;
        float amount=solid*sat(head/g.dx+g.layers-y);
        wet+=amount;
        moment=add(moment,mul(sub(position(g,x,y,z),b->center),amount));
    }
    if(occupied<=0||wet<=0)return;
    float volume=(b->displacement>0?b->displacement:occupied*g.dx*g.dx*g.dx)*wet/occupied;
    Vec arm=mul(moment,1/wet);
    Vec impulse=vec(0,g.density*g.gravity*volume*dt,0);
    Vec torque=cross(add(arm,mul(b->axisY,b->ballast)),impulse);
    load->impulse=add(load->impulse,impulse);load->torque=add(load->torque,torque);
    load->hydrostaticImpulse+=impulse.y;
    load->displacedVolume=volume;load->wetMoment=mul(arm,volume);load->flowMoment=mul(current,volume);
    w->motion[id].velocity=add(w->motion[id].velocity,mul(impulse,b->inverseMass));
    w->motion[id].omega=add(w->motion[id].omega,inertia(b,torque));
}

// Pressure unknowns are p*dt/(rho*dx), in metres per second. At a
// cut face, the flux is a*u_fluid + b*u_wall. The transpose of this
// constraint supplies the impulse and angular impulse on the solid.
void mo_project(MOScratch *w,MOGrid g,MOCell *s,const MOBed *base,const MOHull *bodies,
                int n,float dt,MOReaction *reactions,MOStatistics *stats){
    int sy=plane(g),sz=g.nx+2;
    Geometry *geo=w->geometry;
    Vec *k=w->weights;
    float *q=w->q;
    float mass=g.density*g.dx*g.dx*g.dx;
    w->rowCount=0;w->wetCount=0;
    if(n>w->bodies){w->motion=realloc(w->motion,n*sizeof(*w->motion));w->bodies=n;}
    for(int b=0;b<n;b++){
        w->motion[b].velocity=bodies[b].linear;w->motion[b].omega=bodies[b].angular;
        if(bodies[b].inverseMass>0)w->motion[b].velocity.y-=g.gravity*dt;
        if(bodies[b].parent==b)hydrostatic(w,g,s,base,bodies+b,b,dt,reactions+b);
    }
    FOR_CELLS(g,i){
        int type=w->type[i];
        // Subtract the exact hydrostatic column. Its interior gradient
        // cancels gravity analytically, including over a sloping bottom.
        float rest=g.gravity*((g.layers-y-.5f)*g.dx);
        q[i]=wet_type(type)?((type==OUTLET?w->forcing[i].pressure:s[i].pressure)-rest)*(dt/g.dx):0;
        Vec a=geo[i].open;
        w->predictor[i]=w->next[i];
        k[i]=vec(face_weight(w,i,i+1,a.x),face_weight(w,i,i+sy,a.y),face_weight(w,i,i+sz,a.z));
        int wet=wet_type(type);
        float head=g.gravity*dt*(g.layers-y-.5f);
        if(a.x>0&&wet!=wet_type(w->type[i+1]))
            w->next[i].x+=(wet?head:-head)*(k[i].x/a.x);
        if(a.z>0&&wet!=wet_type(w->type[i+sz]))
            w->next[i].z+=(wet?head:-head)*(k[i].z/a.z);
        if(a.y>0&&wet!=wet_type(w->type[i+sy]))
            w->next[i].y+=(wet?head:g.gravity*dt-head)*(k[i].y/a.y);
        else if(wet && wet_type(w->type[i+sy]))w->next[i].y+=g.gravity*dt;
    }
    FOR_CELLS(g,i){
        if(w->type[i]!=LIQUID)continue;
        float diag=k[i].x+k[i].y+k[i].z+k[i-1].x+k[i-sy].y+k[i-sz].z;
        if(diag<=1e-6f){q[i]=0;continue;}
        w->rhs[i]=-divergence(geo,w->next,i,sy,sz);
        w->inverse[i]=1/diag;
        // The solid area is the difference between the fixed-bed
        // aperture and the aperture after moving shapes were inserted.
        if(n>0 && (geo[i].body>=0 || geo[i+1].body>=0 || geo[i-1].body>=0 ||
           geo[i+sy].body>=0 || geo[i-sy].body>=0 || geo[i+sz].body>=0 || geo[i-sz].body>=0)){
            int offsets[3]={1,sy,sz}, prior=w->rowCount;
            int ids[6],count=0;
            Vec normals[6];
            for(int a=0;a<3;a++)for(int side=-1;side<=1;side+=2){
                int j=i+side*offsets[a],face=side>0?i:j;
                float blocked=fminf(base[i].capacity,base[j].capacity)-comp(geo[face].open,a);
                if(blocked<=1e-7f)continue;
                int owner=geo[j].capacity<geo[i].capacity?geo[j].body:geo[i].body;
                if(owner<0)owner=geo[j].body;
                if(owner<0)continue;
                int lane=0;
                while(lane<count&&ids[lane]!=owner)lane++;
                if(lane==count){ids[count]=owner;normals[count++]=vec(0,0,0);}
                setcomp(&normals[lane],a,comp(normals[lane],a)+side*blocked);
            }
            for(int l=0;l<count;l++)if(dot(normals[l],normals[l])>1e-12f)
                add_row(w,i,ids[l],normals[l],position(g,x,y,z),bodies+ids[l],mass);
            if(w->rowCount>prior)continue;
        }
        w->wet[w->wetCount++]=i;
    }
    for(int j=0;j<w->rowCount;j++){
        RigidRow *r=w->rows+j;
        float rest=g.gravity*dt*(g.layers+.5f-r->index/sy);
        r->hydro=rest-fmaxf(0,rest+reactions[r->body].surface*g.gravity*dt/g.dx);
        apply(r,w->motion+r->body,bodies+r->body,mass*(q[r->index]+r->hydro));
    }
    // Symmetric sweep order removes the systematic directional bias of
    // a single forward relaxation. Pressure is warm-started on every cell.
    for(int sweep=0;sweep<g.iterations;sweep++){
        int rev=sweep&1;
        for(int m=0;m<w->wetCount;m++){
            int i=w->wet[rev?w->wetCount-1-m:m];
            float target=(w->rhs[i]+neighbour_sum(k,q,i,sy,sz))*w->inverse[i];
            q[i]+=1.49f*(target-q[i]);
        }
        for(int j=0;j<w->rowCount;){
            int i=w->rows[j].index,end=j;
            float rhs=w->rhs[i]+neighbour_sum(k,q,i,sy,sz),soft=0;
            while(end<w->rowCount&&w->rows[end].index==i){
                RigidRow *row=w->rows+end++;
                rhs-=solid_div(row,w->motion[row->body]);soft+=row->softness;
            }
            float inv=w->inverse[i];
            float diff=1.17f*(rhs*inv-q[i])/(1+soft*inv);
            q[i]+=diff;
            for(;j<end;j++){
                RigidRow *row=w->rows+j;
                apply(row,w->motion+row->body,bodies+row->body,mass*diff);
            }
        }
    }
    for(int j=0;j<w->rowCount;j++){
        RigidRow *r=w->rows+j;
        MOReaction *load=reactions+r->body;
        float impulse=mass*(q[r->index]+r->hydro);
        load->wettedArea+=norm(r->area)*g.dx*g.dx;
        load->impulse=add(load->impulse,mul(r->area,impulse));
        load->torque=add(load->torque,mul(r->arm,impulse));
        w->rhs[r->index]-=solid_div(r,w->motion[r->body]);
    }
    double square=0;
    int samples=0;
    float peak=0;
    FOR_CELLS(g,i){
        s[i].pressure=wet_type(w->type[i])?q[i]*(g.dx/dt)+g.gravity*((g.layers-y-.5f)*g.dx):0;
        if(w->type[i]==LIQUID && w->inverse[i]>0){
            float err=fabsf((w->rhs[i]+neighbour_sum(k,q,i,sy,sz)-q[i]/w->inverse[i])/g.dx);
            square+=err*err;peak=fmaxf(peak,err);samples++;
        }
        Vec a=geo[i].open;
        Vec v=w->next[i];
        v.x=a.x>0?v.x+(q[i]-q[i+1])*(k[i].x/a.x):0;
        v.y=a.y>0?v.y+(q[i]-q[i+sy])*(k[i].y/a.y):0;
        v.z=a.z>0?v.z+(q[i]-q[i+sz])*(k[i].z/a.z):0;
        s[i].v=v;
    }
    stats->wetCells=samples;
    stats->rmsDivergence=samples?sqrt(square/samples):0;
    stats->maxDivergence=peak;
    // Extend valid liquid velocities one layer into the air. This lets
    // an advancing front carry momentum across the wet/dry classification.
    const int dirs[6]={-1,1,-sy,sy,-sz,sz};
    FOR_CELLS(g,i){
        if(w->type[i]!=DRY)continue;
        for(int a=0;a<3;a++){
            int d=dirs[2*a+1];
            if(w->type[i+d]!=DRY||comp(geo[i].open,a)<=0)continue;
            float weight=0,value=0;
            for(int m=0;m<6;m++){
                int j=i+dirs[m];
                if(wet_type(w->type[j])||wet_type(w->type[j+d])){
                    float f=comp(geo[j].open,a);
                    value+=f*comp(s[j].v,a);weight+=f;
                }
            }
            if(weight>0)setcomp(&s[i].v,a,value/weight);
            else if(w->alpha[i]+w->alpha[i+d]<.001f)setcomp(&s[i].v,a,0);
            else if(a==1&&w->type[i-sy]==SOLID&&s[i].v.y<0)setcomp(&s[i].v,a,0);
        }
    }
}
