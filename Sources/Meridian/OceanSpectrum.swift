import Foundation
import COcean

extension OceanVolume {
    /// A small directional quadrature of the fetch-limited JONSWAP
    /// spectrum. The wind sea and the independently travelling swell
    /// enter through the open rim. Neither sets a time or site of breaking.
    func windBands(sea: Ocean) -> [(Float,Float,Float)] {
        let u=Double(sea.windSpeed ?? 0), f=Double(windFetch), g=Double(sea.gravity)
        guard u>0.1, f>0, g>0 else { return [] }
        let v=windDirection ?? sea.direction
        let turn=atan2f(v.y,v.x)-atan2f(sea.direction.y,sea.direction.x)
        let peak=max(0.877*g/u,22*cbrt(g*g/(u*f)))
        let variance=min(1.67e-7*u*u*f/g,0.00274*pow(u*u/g,2))
        let span=Double(depth)
        let ratios: [(Double,Float)]=[(0.74,0.46),(0.87,-0.32),(0.96,0.11),(1.04,-0.16),
                                     (1.18,0.39),(1.36,-0.52),(1.62,0.20),(2.07,-0.29),(2.54,0.69)]
        var samples=[(Double,Float,Double)](), total=0.0
        for (i,band) in ratios.enumerated() {
            let (r,angle)=band
            let omega=r*peak
            let target=omega*omega/g
            var k=max(target,sqrt(target/span))
            for _ in 0..<6 {
                let t=tanh(k*span)
                k-=(k*t-target)/(t+k*span*(1-t*t))
            }
            let wavelength=2*Double.pi/k
            let sigma=r>1 ? 0.09 : 0.07
            let gamma=exp(-0.5*pow((r-1)/sigma,2))
            let width=i==0 ? 0.13 : r-ratios[i-1].0
            let energy=width*pow(r,-5)*exp(-1.25*pow(r,-4))*pow(3.3,gamma)
            total+=energy
            // The optical pass handles unresolved capillary waves.
            if wavelength>4*Double(cellSize) { samples.append((wavelength,angle+turn,energy)) }
        }
        let deviation=min(sqrt(variance),0.20*span)
        return samples.map { (Float($0.0),$0.1,Float(sqrt(2*$0.2/total)*deviation)) }
    }

    func forcing(_ ocean: Ocean, tick: Int) -> [MOWave] {
        let field=WaveField(ocean,anchor:corner,seconds:Double(tick)*Game.timeStep)
        return field.waves.compactMap { a in
            guard a.wavelength>=3*cellSize, a.amplitude>0 else { return nil }
            return MOWave(kx:a.k.x,kz:a.k.y,phase:a.phase,omega:a.omega,amplitude:a.amplitude,harmonic:a.sharpness)
        }
    }
}
