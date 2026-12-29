public import SwiftTUICore

/// The side of a bevel that catches the light.
public enum BevelState: Sendable {
  case raised
  case pressed
}

extension View {
  /// Draws opposing light and dark edges inside the view. Allow one cell
  /// of padding on each side. Pass the same surface colour as the background.
  public func bevel(_ surface: Color, state: BevelState = .raised) -> some View {
    let highlight = surface.mixed(with: .white, amount: 0.38)
    let shade = surface.mixed(with: .black, amount: 0.38)
    return
      self
      .border(state == .raised ? highlight : shade, style: .single, sides: [.top, .leading])
      .border(state == .raised ? shade : highlight, style: .single, sides: [.bottom, .trailing])
  }
}
