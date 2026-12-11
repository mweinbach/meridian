#include "Field.h"

// Dual surface nets. Every occupied/empty crossing gets a quad, including
// down-facing crossings and disconnected sheets. The rim has one edge per
// column so that the offshore tessellation can share its actual vertices.
typedef struct { Vec p; int a,b; } Edge;
typedef struct { Vec mean; float count; } Neighbours;

static void face(MOSurface *m, int *map,int i,int a,int b,int reverse){
    uint32_t x=map[i],y=map[i-a],z=map[i-a-b],w=map[i-b];
    if(reverse){uint32_t tmp=y;y=w;w=tmp;}
    uint32_t *t=m->indices+m->indexCount;
    t[0]=x;t[1]=y;t[2]=z;t[3]=x;t[4]=z;t[5]=w;
    m->indexCount+=6;
}

static void normals(MOSurface m,Neighbours *sum,int smoothPass){
    memset(sum,0,m.vertexCount*sizeof(*sum));
    for(int i=0;i<m.indexCount;i+=3){
        unsigned a=m.indices[i],b=m.indices[i+1],c=m.indices[i+2];
        Vec x=m.vertices[a].position,y=m.vertices[b].position,z=m.vertices[c].position;
        Vec n=cross(sub(y,x),sub(z,x));
        if(smoothPass){
            sum[a].mean=add(sum[a].mean,add(y,z));sum[a].count+=2;
            sum[b].mean=add(sum[b].mean,add(x,z));sum[b].count+=2;
            sum[c].mean=add(sum[c].mean,add(x,y));sum[c].count+=2;
        }else{
            sum[a].mean=add(sum[a].mean,n);
            sum[b].mean=add(sum[b].mean,n);
            sum[c].mean=add(sum[c].mean,n);
        }
    }
    if(smoothPass)for(int k=0;k<m.borderCount;k++)sum[m.border[k]].count=0;
    for(int i=0;i<m.vertexCount;i++){
        MOSurfacePoint *p=m.vertices+i;
        if(!smoothPass){
            p->normal=dot(sum[i].mean,sum[i].mean)>1e-20f?unit(sum[i].mean):vec(0,1,0);
        }else if(sum[i].count>0){
            Vec avg=mul(sum[i].mean,1/sum[i].count);
            p->position=mix(p->position,avg,smoothPass==1?.38f:-.26f);
        }
    }
}

MOSurface mo_surface(MOGrid g,const MOCell *s,const MOColumn *columns){
    const int sy=plane(g),sz=g.nx+2;
    const int total=(int)mo_count(g);
    float *phi=calloc(total,sizeof(float));
    float *shift=calloc(g.nx*g.nz,sizeof(float));
    int *map=calloc(total,sizeof(int));
    MOSurface mesh={0};
    for(int z=0;z<g.nz;z++)for(int x=0;x<g.nx;x++){
        int column=x+z*g.nx;
        const MOColumn *c=columns+column;
        int edge=x<g.nx-x-1?x:g.nx-x-1;
        edge=edge<z?edge:z;edge=edge<g.nz-z-1?edge:g.nz-z-1;
        // Warp the vertical coordinates in the wave tank's outer
        // relaxation band. The two perimeter rows meet the exterior at
        // a regular XZ spacing whatever the passing wave elevation.
        float level=clamp(c->elevation/g.dx,1.1f-g.layers,g.ny-g.layers-1.1f);
        shift[column]=level*(1-smooth(1,5,(float)edge));
        for(int y=0,i=cell(g,x,0,z);y<g.ny;y++,i+=sy){
            float value;
            if(y==0)value=.5f;
            else if(y==g.ny-1)value=-.5f;
            else if(edge<5||s[i].capacity<.01f){
                value=clamp(level-shift[column]-(y+.5f-g.layers),-1,1);
            }else{
                value=alpha(s[i])-.5f;
            }
            phi[i]=value;
        }
    }
    int capacity=(g.nx+1)*(g.nz+1)*2;
    mesh.vertices=malloc(capacity*sizeof(MOSurfacePoint));
    mesh.indices=malloc(capacity*18*sizeof(uint32_t));
    mesh.border=malloc(2*(g.nx+g.nz)*sizeof(uint32_t));
    const int d[8]={0,1,sy,sy+1,sz,sz+1,sy+sz,sy+sz+1};
    for(int y=1;y<g.ny;y++)for(int z=1;z<g.nz;z++)for(int x=1;x<g.nx;x++){
        int i=cell(g,x,y,z),low=i-1-sz-sy;
        unsigned mask=0;
        for(int a=0;a<8;a++)if(phi[low+d[a]]>=0)mask|=1u<<a;
        if(mask==0||mask==255)continue;
        if(mesh.vertexCount>=capacity){
            capacity*=2;
            mesh.vertices=realloc(mesh.vertices,capacity*sizeof(MOSurfacePoint));
            mesh.indices=realloc(mesh.indices,capacity*18*sizeof(uint32_t));
        }
        int index=mesh.vertexCount++;
        map[i]=index;
        Vec sum=vec(0,0,0);float samples=0;
        float foam=0,weight=0;
        for(int k=0;k<8;k++){
            int a=low+d[k];
            float f=phi[a];
            if(f>=0){
                foam+=s[a].foam;weight+=1;
            }
            for(int axis=0;axis<3;axis++){
                int bit=1<<axis;
                if(k&bit)continue;
                float b=phi[low+d[k+bit]];
                if((f>=0)==(b>=0))continue;
                float t=f/(f-b);
                Vec p=vec((k&1)-.5f,((k>>1)&1)-.5f,((k>>2)&1)-.5f);
                setcomp(&p,axis,t-.5f);
                sum=add(sum,p);samples++;
            }
        }
        Vec p=mul(sum,1/samples);
        int col=x+z*g.nx;
        float lift=.25f*(shift[col]+shift[col-1]+shift[col-g.nx]+shift[col-g.nx-1]);
        p=add(p,vec(x,y-g.layers+lift,z));
        if(x==1||z==1||x==g.nx-1||z==g.nz-1){p.x=x;p.z=z;}
        p=mul(p,g.dx);
        float sky=.25f*(columns[col].foam+columns[col-1].foam+columns[col-g.nx].foam+columns[col-g.nx-1].foam);
        float breaker=.25f*(columns[col].breaking+columns[col-1].breaking+
                              columns[col-g.nx].breaking+columns[col-g.nx-1].breaking);
        mesh.vertices[index]=(MOSurfacePoint){p,vec(0,1,0),fmaxf(.74f*sky,foam/fmaxf(1,weight)),breaker};
        int lowWet=mask&1;
        if(y>1&&z>1&&lowWet!=((mask>>1)&1))face(&mesh,map,i,sy,sz,!lowWet);
        if(z>1&&x>1&&lowWet!=((mask>>2)&1))face(&mesh,map,i,sz,1,!lowWet);
        if(x>1&&y>1&&lowWet!=((mask>>4)&1))face(&mesh,map,i,1,sy,!lowWet);
    }
    const int y=g.layers;
    for(int z=1;z<g.nz-1;z++)mesh.border[mesh.borderCount++]=map[cell(g,1,y,z)];
    for(int x=1;x<g.nx-1;x++)mesh.border[mesh.borderCount++]=map[cell(g,x,y,g.nz-1)];
    for(int z=g.nz-1;z>1;z--)mesh.border[mesh.borderCount++]=map[cell(g,g.nx-1,y,z)];
    for(int x=g.nx-1;x>1;x--)mesh.border[mesh.borderCount++]=map[cell(g,x,y,1)];
    free(shift);free(phi);free(map);
    Neighbours *sum=malloc(sizeof(*sum)*mesh.vertexCount);
    normals(mesh,sum,1);
    normals(mesh,sum,2);
    normals(mesh,sum,0);
    free(sum);
    return mesh;
}
void mo_free_surface(MOSurface mesh){
    free(mesh.vertices);free(mesh.indices);free(mesh.border);
}
