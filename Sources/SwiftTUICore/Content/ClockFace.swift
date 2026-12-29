import SwiftTUIVendorFiglet

/// Original SwiftTUI artwork, distributed under this package's MIT license.
/// The last blank column of a digit separates adjacent characters. FIGlet
/// full-width layout (-1) disables kerning even next to a narrow digit.
enum ClockFace {
  static let library: FigletFontLibrary = {
    let drawings = [
      "###  #  ### ### # # ### ### ### ### ###",
      "# # ##    #   # # # #   #     # # # # #",
      "# #  #  ### ### ### ### ###   # ### ###",
      "# #  #  #     #   #   # # #   # # #   #",
      "### ### ### ###   # ### ###   # ### ###",
    ].map(Array.init)
    var data = "flf2a$ 5 5 6 -1 1\nSwiftTUI Digits (MIT)\n"
    for scalar in 32...126 {
      for row in 0..<5 {
        switch scalar {
        case 32: data += "$$"
        case 45: data += row == 2 ? "### " : "    "
        case 46: data += row == 4 ? "# " : "  "
        case 48...57:
          let start = (scalar - 48) * 4
          data += String(drawings[row][start..<(start + 3)]) + " "
        case 58: data += row == 1 || row == 3 ? "# " : "  "
        default: break
        }
        data += row == 4 ? "@@\n" : "@\n"
      }
    }
    return FigletFontLibrary(name: "SwiftTUI", fontData: ["digits.flf": data])
  }()
}
