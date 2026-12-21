import Foundation

public enum LocationFormat {
    /// Degrees / minutes / seconds with N/S/E/W, e.g. `39°44′21″N, 104°59′25″W`.
    public static func dms(latitude: Double, longitude: Double) -> String {
        "\(dmsComponent(latitude, positive: "N", negative: "S")), \(dmsComponent(longitude, positive: "E", negative: "W"))"
    }

    public static func coordinateKey(latitude: Double, longitude: Double) -> String {
        String(format: "%.5f,%.5f", latitude, longitude)
    }

    private static func dmsComponent(_ value: Double, positive: String, negative: String) -> String {
        let hemi = value >= 0 ? positive : negative
        let absValue = abs(value)
        let degrees = Int(absValue)
        let minutesFull = (absValue - Double(degrees)) * 60
        let minutes = Int(minutesFull)
        let seconds = Int(round((minutesFull - Double(minutes)) * 60))
        // Handle carry from rounding (e.g. 59.9″ → 60″).
        if seconds == 60 {
            let adjustedMinutes = minutes + 1
            if adjustedMinutes == 60 {
                return String(format: "%d°0′0″%@", degrees + 1, hemi)
            }
            return String(format: "%d°%d′0″%@", degrees, adjustedMinutes, hemi)
        }
        return String(format: "%d°%d′%d″%@", degrees, minutes, seconds, hemi)
    }
}
