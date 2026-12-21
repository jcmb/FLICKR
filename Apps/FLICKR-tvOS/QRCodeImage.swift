import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

enum QRCodeImage {
    static func uiImage(from string: String, dimension: CGFloat = 480) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        let scaleX = dimension / output.extent.size.width
        let scaleY = dimension / output.extent.size.height
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

struct QRCodeView: View {
    let string: String
    var dimension: CGFloat = 420

    var body: some View {
        Group {
            if let image = QRCodeImage.uiImage(from: string, dimension: dimension) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: dimension, height: dimension)
                    .padding(24)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Text("Could not create QR code")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Sign-in QR code")
    }
}
