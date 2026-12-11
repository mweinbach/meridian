#include "Field.h"

// Keep disjoint intervals intact. A folded sheet can pass above an air
// pocket and meet the main body of water again in the next column.
void mo_columns(MOGrid g,const MOCell *s,const MOBed *bed,MOColumn *columns){
    int sy=plane(g),sz=g.nx+2;
    for(int z=0;z<g.nz;z++)for(int x=0;x<g.nx;x++){
        int first=cell(g,x,0,z),last=-1,solidGap=0;
        MOColumn c={0};
        c.bottom=-g.layers*g.dx;
        for(int j=0,i=first;j<g.ny;j++,i+=sy){
            if(bed[i].capacity<1&&last<0)c.bottom=(j-g.layers+1-bed[i].capacity)*g.dx;
            float a=alpha(s[i]);
            if(a<.5f){
                if(s[i].capacity<=1e-6f)solidGap=1;
                continue;
            }
            // A submerged brace separates wet cells but has no free
            // surface. Only an air gap can mark an overturning sheet.
            if(last<0||(last<j-1&&!solidGap))c.layers++;
            solidGap=0;
            last=j;
            float extension=alpha(s[i+sy]);
            c.highest=(j-g.layers+a+extension)*g.dx;
            if(c.layers==1)c.elevation=c.highest;
            if(extension<.5f){
                Vec v=flow(s,i,sy,sz);
                if(extension>0)v=mix(v,flow(s,i+sy,sy,sz),extension);
                float squeeze=s[i-1].v.x-s[i].v.x+s[i-sz].v.z-s[i].v.z;
                c.velocity=v;
                c.convergence=fmaxf(0,squeeze)/g.dx;
                float spin=0;
                if(x>0&&x+1<g.nx&&z>0&&z+1<g.nz&&j>0&&j+1<g.ny){
                    Vec dx=sub(s[i+1].v,s[i-1].v),dy=sub(s[i+sy].v,s[i-sy].v),dz=sub(s[i+sz].v,s[i-sz].v);
                    spin=norm(vec(dy.z-dz.y,dz.x-dx.z,dx.y-dy.x))*.5f/g.dx;
                }
                c.vorticity=spin;
                c.foam=fmaxf(c.foam,fmaxf(s[i].foam,s[i+sy].foam*extension*2));
            }
        }
        if(last<0){
            c.highest=c.elevation=c.bottom;
        }else{
            float front=0;
            int i=first+last*sy;
            if(x>0&&x+1<g.nx&&z>0&&z+1<g.nz){
                front=fmaxf(fabsf(alpha(s[i+1])-alpha(s[i-1])),fabsf(alpha(s[i+sz])-alpha(s[i-sz])));
            }
            float v=sqrtf(fmaxf(1e-8f,g.gravity*g.dx));
            c.breaking=fmaxf(c.layers>1?1.f:0,smooth(.1f,.67f,c.convergence*g.dx/v)*smooth(.25f,.95f,front));
        }
        columns[z*g.nx+x]=c;
    }
}
