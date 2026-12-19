/// The colours of the device colour spaces, for what cannot keep its own.
package enum PdfDeviceColors {
    /// CMYK to RGB as xpdf and poppler convert device CMYK without a colour profile: the RGB of each of the sixteen
    /// ink combinations (a press's cyan is 0/173/239, its black 35/31/32), weighted by how much of each the colour has.
    package static func cmykToRgb(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> (r: Double, g: Double, b: Double) {
        let (c1, m1, y1, k1) = (1 - c, 1 - m, 1 - y, 1 - k)
        var x = c1 * m1 * y1 * k1
        var (r, g, b) = (x, x, x)
        x = c1 * m1 * y1 * k
        r += 0.1373 * x
        g += 0.1216 * x
        b += 0.1255 * x
        x = c1 * m1 * y * k1
        r += x
        g += 0.9490 * x
        x = c1 * m1 * y * k
        r += 0.1098 * x
        g += 0.1020 * x
        x = c1 * m * y1 * k1
        r += 0.9255 * x
        b += 0.5490 * x
        x = c1 * m * y1 * k
        r += 0.1412 * x
        x = c1 * m * y * k1
        r += 0.9294 * x
        g += 0.1098 * x
        b += 0.1412 * x
        x = c1 * m * y * k
        r += 0.1333 * x
        x = c * m1 * y1 * k1
        g += 0.6784 * x
        b += 0.9373 * x
        x = c * m1 * y1 * k
        g += 0.0588 * x
        b += 0.1412 * x
        x = c * m1 * y * k1
        g += 0.6510 * x
        b += 0.3137 * x
        x = c * m1 * y * k
        g += 0.0745 * x
        x = c * m * y1 * k1
        r += 0.1804 * x
        g += 0.1922 * x
        b += 0.5725 * x
        x = c * m * y1 * k
        b += 0.0078 * x
        x = c * m * y * k1
        r += 0.2118 * x
        g += 0.2119 * x
        b += 0.2235 * x
        return (r, g, b)
    }
}
