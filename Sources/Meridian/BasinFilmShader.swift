/// Shared by the Metal raster and ray pipelines and the GL rasterizer.
/// Read exact cells. A bilinear blend through a bank can lift an unrelated
/// pool to the top of the wall, or wet a deck below a suspended channel.
@_spi(MeridianShaders) public let meridianBasinFilm = """
    int row = int(params.x);
    float3 p = point;
    p.y += params.w;
    float absorb = clamp(0.3f*response.x + 0.85f*sqrt(response.y),0.0f,1.0f);
    float wick = 0.003f+params.z*(1.0f+18.0f*absorb);
    float wet = 0.0f, retained = 0.0f;
    int carrier = int(response.z);
    for (int grid = 0; grid < int(params.y); ++grid) {
        float4 a = BASIN_FETCH(3*grid,row);
        float4 b = BASIN_FETCH(3*grid+1,row);
        float4 t = BASIN_FETCH(3*grid+2,row);
        float3 local = p-a.xyz-b.xyz;
        float2 q = local.xz/a.w+0.68f*normal.xz;
        float x = dot(q,t.xy)+0.5f*t.z;
        float z = q.y*t.x-q.x*t.y+0.5f*t.w;
        if (x < 0.0f || x >= t.z || z < 0.0f || z >= t.w) continue;
        int slot = int(z)*int(t.z)+int(x);
        float4 cell = BASIN_FETCH(slot%\(BasinFilm.side),row+int(b.w)+slot/\(BasinFilm.side));
        float h = local.y-cell.x;
        if (h < -min(0.018f,a.w*0.25f)) continue;
        if (cell.y > 0.0f) wet = max(wet,1.0f-smoothstep(0.0f,wick,h-cell.y));
        if (carrier == 0 && cell.z > 0.0f) {
            float fade = exp2(-cell.w/(0.45f+3.5f*absorb))*(1.0f-smoothstep(13.0f,16.0f,cell.w));
            retained = max(retained,fade*(1.0f-smoothstep(0.0f,1.6f*wick,h-cell.z)));
        }
    }
    if (carrier > 0) {
        int index = 3*(carrier-1);
        float4 body = BASIN_FETCH(index,row+1);
        float4 plane = BASIN_FETCH(index+1,row+1);
        float s = dot(p-body.xyz,plane.xyz);
        if (s >= plane.w) {
            float h = s-BASIN_FETCH(index+2,row+1).w;
            float fade = exp2(-body.w/(0.45f+3.5f*absorb))*(1.0f-smoothstep(13.0f,16.0f,body.w));
            retained = max(retained,fade*(1.0f-smoothstep(0.0f,1.6f*wick,h)));
        }
    }
    return float2(max(wet,retained*0.94f)*(0.33f+0.25f*absorb),max(wet,0.68f*retained));
"""
