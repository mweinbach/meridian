/// One evaluator for Metal raster, Metal path hits and GL/GLES fragments.
/// Node kinds and register limits come from the same compiler as the CPU.
/// The four constant sampler references also work on ES 3.0, where variable
/// indexing of sampler arrays isn't portable.
extension ShaderGraph {
    static let fragmentBindings = (["device const float4 *sgCode [[buffer(7)]]"]
        + (0..<maxTextures).map { "texture2d<float> sgImage\($0) [[texture(\(27 + $0))]]" }).joined(separator: ", ")
    @_spi(MeridianShaders) public static var glsl: String { shaderSource(metal: false) }

    static func shaderSource(metal: Bool) -> String {
        let v2 = metal ? "float2" : "vec2", v3 = metal ? "float3" : "vec3", v4 = metal ? "float4" : "vec4"
        let sources = (0..<maxTextures).map { "sgImage\($0)" }
        let arguments = metal ? "device const float4 *sgCode, " + sources.map { "texture2d<float> \($0), " }.joined() : ""
        let declarations = metal
            ? "constexpr sampler sgTiled(coord::normalized, address::repeat, filter::linear);"
            : "uniform highp sampler2D sgCode, \(sources.joined(separator: ", "));"
        func word(_ index: String) -> String {
            metal ? "sgCode[\(index)]" : "texelFetch(sgCode, ivec2(\(index), 0), 0)"
        }
        func read(_ index: Int) -> String {
            metal ? "\(sources[index]).sample(sgTiled, q, level(0.0)).rgb" : "textureLod(\(sources[index]), q, 0.0).rgb"
        }
        let sample = sources.indices.dropLast().map { "p.x == \($0).0 ? \(read($0)) : " }.joined() + read(sources.count - 1)
        return """
        \(declarations)
        float sgWrap(float x) { return x - 251.0*floor(x/251.0); }
        float sgHash(float x, float y) {
            float n = sgWrap(sgWrap(x)*37.0 + sgWrap(y)*113.0);
            return sgWrap((n*n+31.0)*157.0+n)/250.0;
        }
        float sgNoise(\(v2) q) {
            \(v2) cell = floor(q), f = q-cell, t = f*f*(3.0-2.0*f);
            float lo = mix(sgHash(cell.x,cell.y),sgHash(cell.x+1.0,cell.y),t.x);
            float hi = mix(sgHash(cell.x,cell.y+1.0),sgHash(cell.x+1.0,cell.y+1.0),t.x);
            return mix(lo,hi,t.y);
        }
        struct GraphSurface { \(v3) tint; float rough; float metal; };
        \(metal ? "__attribute__((noinline)) " : "")GraphSurface evaluateGraph(\(arguments)\(v2) uv, float facing, float rough, float metal) {
            GraphSurface result;
            result.tint = \(v3)(1.0); result.rough = rough; result.metal = metal;
            \(v4) header = \(word("0"));
            if (header.x == 0.0) return result;
            \(v3) r[\(1 + liveNodes)];
            r[0] = \(v3)(0.0);
            for (int i = 1; i <= int(header.x); ++i) {
                \(v4) op = \(word("2*i-1")), p = \(word("2*i"));
                \(v3) a = r[int(op.y)], b = r[int(op.z)], c = r[int(op.w)], value;
                \(v2) q = op.y == 0.0 ? uv : a.xy;
                switch (int(op.x)) {
                case \(Kind.uv.opcode): value = \(v3)(uv, 0.0); break;
                case \(Kind.mapping.opcode): value = \(v3)(q * p.xy + p.zw, 0.0); break;
                case \(Kind.u.opcode): value = \(v3)(q.x); break;
                case \(Kind.v.opcode): value = \(v3)(q.y); break;
                case \(Kind.facing.opcode): value = \(v3)(clamp(abs(facing), 0.0, 1.0)); break;
                case \(Kind.scalar.opcode): value = \(v3)(p.x); break;
                case \(Kind.color.opcode): value = p.xyz; break;
                case \(Kind.image.opcode): case \(Kind.normalImage.opcode): value = \(sample); break;
                case \(Kind.normalMap.opcode): value = op.y == 0.0 ? \(v3)(0.5,0.5,1.0) : a; break;
                case \(Kind.rgb.opcode): value = \(v3)(a.x,b.x,c.x); break;
                case \(Kind.combineUV.opcode): value = \(v3)(a.x,b.x,0.0); break;
                case \(Kind.rotate.opcode): {
                    float angle = 6.28318530718*b.x;
                    \(v2) d = q - \(v2)(0.5);
                    value = \(v3)(0.5 + d.x*cos(angle) - d.y*sin(angle), 0.5 + d.x*sin(angle) + d.y*cos(angle), 0.0);
                    break;
                }
                case \(Kind.noise.opcode): value = \(v3)(sgNoise(q*p.x)); break;
                case \(Kind.checker.opcode): {
                    float cell = floor(q.x*p.x) + floor(q.y*p.x);
                    value = \(v3)(cell - 2.0*floor(cell*0.5)); break;
                }
                case \(Kind.wave.opcode): value = \(v3)(0.5 + 0.5*sin(6.28318530718*q.x*p.x)); break;
                case \(Kind.add.opcode): value = a + b; break;
                case \(Kind.subtract.opcode): value = a - b; break;
                case \(Kind.divide.opcode): value = abs(b.x) < 0.000001 ? \(v3)(0.0) : a/b.x; break;
                case \(Kind.minimum.opcode): value = min(a,b); break;
                case \(Kind.maximum.opcode): value = max(a,b); break;
                case \(Kind.power.opcode): value = \(v3)(a.x > 0.0 ? pow(a.x,clamp(b.x,-16.0,16.0)) : 0.0); break;
                case \(Kind.clamp.opcode): value = clamp(a,\(v3)(0.0),\(v3)(1.0)); break;
                case \(Kind.smoothstep.opcode): {
                    float t = b.x == a.x ? (c.x < a.x ? 0.0 : 1.0) : clamp((c.x-a.x)/(b.x-a.x),0.0,1.0);
                    value = \(v3)(t*t*(3.0-2.0*t)); break;
                }
                case \(Kind.invert.opcode): value = \(v3)(1.0) - a; break;
                case \(Kind.luminance.opcode): value = \(v3)(dot(a, \(v3)(0.2126,0.7152,0.0722))); break;
                case \(Kind.multiply.opcode): case \(Kind.tint.opcode): case \(Kind.scaleColor.opcode):
                    value = a*b; break;
                case \(Kind.mix.opcode): case \(Kind.blend.opcode):
                    value = mix(a,b,clamp(c.x,0.0,1.0)); break;
                default: value = \(v3)(0.0); break;
                }
                r[i] = clamp(value, \(v3)(-65504.0), \(v3)(65504.0));
            }
            if (header.y != 0.0) result.tint = clamp(r[int(header.y)], \(v3)(0.0), \(v3)(1.0));
            if (header.z != 0.0) result.rough = clamp(r[int(header.z)].x, 0.0, 1.0);
            if (header.w != 0.0) result.metal = clamp(r[int(header.w)].x, 0.0, 1.0);
            return result;
        }

        """
    }
}
