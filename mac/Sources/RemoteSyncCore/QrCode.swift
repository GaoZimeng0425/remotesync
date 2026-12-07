import CoreImage

public enum QrCode {
    /// 出一张二维码（纠错级别 M），原生尺寸是每模块 1px，放大交给视图层用最近邻插值
    public static func image(for text: String) -> CIImage? {
        let filter = CIFilter(name: "CIQRCodeGenerator")
        // kCIInputMessageKey 没对 Swift 暴露，只能用字面量
        filter?.setValue(Data(text.utf8), forKey: "inputMessage")
        filter?.setValue("M", forKey: "inputCorrectionLevel")
        return filter?.outputImage
    }
}
