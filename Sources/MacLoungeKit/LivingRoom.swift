import Foundation

public struct BowlReading: Equatable, Sendable {
    public let percent: Int
    public var remaining: Double { Double(100 - percent) / 100 }

    public init?(percent: Double?) {
        guard let percent, (0...100).contains(percent) else { return nil }
        self.percent = Int(percent.rounded())
    }
}

/// Low-order solar and lunar series for the illustrated window, not navigation.
/// Angles are radians internally. The default view is Seoul, without location access.
/// Orbital terms and perturbations: https://stjarnhimlen.se/comp/ppcomp.html
public struct RoomSky: Sendable {
    public struct Position: Sendable {
        public let azimuth: Double
        public let altitude: Double
    }

    public let sun: Position
    public let moon: Position
    public let illuminated: Double
    public let towardSun: (x: Double, y: Double)

    public init(date: Date, latitude: Double = 37.5665, longitude: Double = 126.978) {
        let rad = Double.pi / 180
        let d = (date.timeIntervalSince1970 - 946728000) / 86400 // J2000.0
        let solarMean = (280.46646 + 0.98564736 * d) * rad
        let s = (357.52911 + 0.98560028 * d) * rad
        let solar = solarMean + rad * (1.915 * sin(s) + 0.020 * sin(2 * s))
        let lunarMean = (218.31645 + 13.17639648 * d) * rad
        let m = (134.9634 + 13.06499295 * d) * rad
        let f = (93.2721 + 13.22935024 * d) * rad
        let elongation = lunarMean - solarMean
        let twice = 2 * elongation
        let orbit = 6.289 * sin(m) + 0.214 * sin(2 * m) - 0.114 * sin(2 * f)
        let corrections = 1.274 * sin(twice - m) + 0.658 * sin(twice) - 0.186 * sin(s)
        let lunar = lunarMean + rad * (orbit + corrections)
        let lat = rad * (5.128 * sin(f) + 0.280 * sin(m + f) + 0.277 * sin(m - f) + 0.173 * sin(twice - f))
        let obliquity = (23.4393 - 0.000000356 * d) * rad
        let sidereal = (280.46062 + 360.98564737 * d + longitude) * rad
        let phi = latitude * rad

        func local(_ lon: Double, _ lat: Double, parallax: Double) -> Position {
            let x = cos(lon) * cos(lat)
            let y = sin(lon) * cos(lat) * cos(obliquity) - sin(lat) * sin(obliquity)
            let z = sin(lon) * cos(lat) * sin(obliquity) + sin(lat) * cos(obliquity)
            let meridian = cos(sidereal) * x + sin(sidereal) * y
            let east = cos(sidereal) * y - sin(sidereal) * x
            let north = cos(phi) * z - sin(phi) * meridian
            let up = sin(phi) * z + cos(phi) * meridian - parallax
            let azimuth = (atan2(east, north) / rad + 360).truncatingRemainder(dividingBy: 360)
            let height = atan2(up, hypot(east, north)) / rad
            let refraction = height > -1 && height < 85 ? 1.02 / tan((height + 10.3 / (height + 5.11)) * rad) / 60 : 0
            return Position(azimuth: azimuth, altitude: height + refraction)
        }

        sun = local(solar, 0, parallax: 0)
        moon = local(lunar, lat, parallax: 1 / (60.27 - 3.28 * cos(m) - 0.58 * cos(twice - m)))
        illuminated = (1 - cos(lunar - solar) * cos(lat)) / 2
        let a = sun.altitude * rad, b = moon.altitude * rad
        let delta = (sun.azimuth - moon.azimuth) * rad
        towardSun = (cos(a) * sin(delta), sin(b) * cos(a) * cos(delta) - cos(b) * sin(a))
    }
}
