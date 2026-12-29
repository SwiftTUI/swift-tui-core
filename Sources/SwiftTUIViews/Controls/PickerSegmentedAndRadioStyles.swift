import SwiftTUICore

// The segmented and radio-group picker style bodies.
//
// `SegmentedPickerStyleBody` lays options out horizontally as adjacent
// segments; `RadioGroupPickerStyleBody` stacks them with radio marks. Each
// has its own exclusively-used `private` renderer (`segmentedSegmentView`,
// `radioGroupRow`).
//
// See also `PickerMenuStyle.swift`, `PickerInlineStyle.swift`,
// and `PickerSharedRendering.swift`.

package struct SegmentedPickerStyleBody: View {
  let configuration: PickerStyleConfiguration

  @MainActor
  @ViewBuilder
  package var body: some View {
    let containerChrome = configuration.styleEnvironment.controlChrome(
      isEnabled: configuration.isEnabled,
      isFocused: configuration.isFocused && configuration.showsFocusEffect
    )

    VStack(alignment: .leading, spacing: 0) {
      configuration.label
        .foregroundStyle(configuration.headingStyle)
      HStack(alignment: .center, spacing: 1) {
        ForEach(0..<configuration.options.count) { index in
          segmentedSegmentView(
            option: configuration.options[index],
            configuration: configuration
          )
          if index < configuration.options.count - 1 {
            Divider()
          }
        }
      }
      .padding(.init(horizontal: 1, vertical: 1))
      .background {
        RoundedRectangle(cornerRadius: 1).inset(by: 1).fill(.background)
      }
      .overlay {
        RoundedRectangle(cornerRadius: 1).strokeBorder(
          containerChrome.borderStyle,
          style: configuration.isFocused && configuration.showsFocusEffect ? .heavy : .init()
        )
      }
    }
    .foregroundStyle(containerChrome.foregroundStyle)
    .drawMetadata(.init(opacity: containerChrome.opacity))
  }
}

struct CompactSegmentedPickerBody: View {
  let configuration: PickerStyleConfiguration

  var body: some View {
    let environment = configuration.styleEnvironment
    let focused = configuration.isFocused && configuration.showsFocusEffect
    let glyphs = environment.chromeGlyphs
    let brackets = environment.glyphTier == .ascii || environment.differentiatesWithoutColor
    let leading = brackets ? glyphs.segmentLeading : "▐"
    let trailing = brackets ? glyphs.segmentTrailing : "▌"
    HStack(alignment: .center, spacing: 1) {
      controlFocusRail(
        glyphs: glyphs, isVisible: focused, style: .semantic(.tint),
        reservesSpaceWhenHidden: true)
      configuration.label.lineLimit(1)
        .foregroundStyle(
          environment.resolvedStyle(for: configuration.isEnabled ? .foreground : .placeholder))
      HStack(spacing: 0) {
        ForEach(0..<configuration.options.count) { index in
          let option = configuration.options[index]
          let chrome = environment.controlChrome(
            isEnabled: option.isEnabled, isFocused: focused && option.isSelected,
            isSelected: option.isSelected)
          let fill = option.isEnabled ? AnyShapeStyle(.tint) : chrome.foregroundStyle
          option.route {
            HStack(spacing: 0) {
              cap(leading, selected: option.isSelected, fill: fill)
              Text(option.label).lineLimit(1)
                .underline(focused && option.isSelected)
                .foregroundStyle(
                  option.isSelected ? chrome.contentBackgroundStyle : chrome.foregroundStyle
                )
                .background { if option.isSelected { Rectangle().fill(fill) } }
                .controlStateCue(environment, isEnabled: option.isEnabled)
              cap(trailing, selected: option.isSelected, fill: fill)
            }
            .drawMetadata(.init(opacity: chrome.opacity))
          }
        }
      }
    }
  }

  private func cap(_ glyph: String, selected: Bool, fill: AnyShapeStyle) -> some View {
    let width = layoutText(for: glyph, width: nil).size.width
    return Text(selected ? glyph : String(repeating: " ", count: width)).foregroundStyle(fill)
  }
}

package struct RadioGroupPickerStyleBody: View {
  let configuration: PickerStyleConfiguration

  @MainActor
  @ViewBuilder
  package var body: some View {
    let containerChrome = configuration.styleEnvironment.controlChrome(
      isEnabled: configuration.isEnabled,
      isFocused: configuration.isFocused && configuration.showsFocusEffect
    )

    VStack(alignment: .leading, spacing: 0) {
      configuration.label
        .foregroundStyle(configuration.headingStyle)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(0..<configuration.options.count) { index in
          let option = configuration.options[index]
          option.route {
            radioGroupRow(
              label: option.label,
              isSelected: option.isSelected,
              isFocused: configuration.isActiveNavigation
                && configuration.showsFocusEffect
                && option.isSelected,
              isEnabled: option.isEnabled,
              styleEnvironment: configuration.styleEnvironment
            )
          }
        }
      }
      .padding(.init(horizontal: 1, vertical: 1))
      .background {
        RoundedRectangle(cornerRadius: 1).inset(by: 1).fill(.background)
      }
      .overlay {
        RoundedRectangle(cornerRadius: 1).strokeBorder(
          containerChrome.borderStyle,
          style: configuration.isFocused && configuration.showsFocusEffect ? .heavy : .init()
        )
      }
    }
    .foregroundStyle(containerChrome.foregroundStyle)
    .drawMetadata(.init(opacity: containerChrome.opacity))
    .fixedSize(horizontal: false, vertical: true)
    .layoutMetadata(
      .init(
        minimumHeight: 1 + configuration.options.count + 2
      )
    )
  }
}

@MainActor
private func segmentedSegmentView(
  option: PickerStyleConfiguration.Option,
  configuration: PickerStyleConfiguration
) -> some View {
  let isSelected = option.isSelected
  let segmentChrome = configuration.styleEnvironment.controlChrome(
    isEnabled: option.isEnabled,
    isFocused: configuration.isActiveNavigation && configuration.showsFocusEffect && isSelected,
    isSelected: isSelected
  )
  // Reserve the same space on every segment so the pointer routes stay
  // put as selection moves, even when the author supplies wider marks.
  let label: String
  if configuration.styleEnvironment.differentiatesWithoutColor {
    let glyphs = configuration.styleEnvironment.chromeGlyphs
    func mark(_ glyph: String) -> String {
      isSelected
        ? glyph : String(repeating: " ", count: layoutText(for: glyph, width: nil).size.width)
    }
    label = mark(glyphs.segmentLeading) + option.label + mark(glyphs.segmentTrailing)
  } else {
    label = option.label
  }
  return option.route {
    Text(label)
      .controlStateCue(configuration.styleEnvironment, isEnabled: option.isEnabled)
      .lineLimit(1)
      .background {
        if isSelected {
          Rectangle().fill(option.isEnabled ? AnyShapeStyle(.tint) : segmentChrome.foregroundStyle)
        } else if configuration.isActiveNavigation && configuration.showsFocusEffect {
          Rectangle().inset(by: 1).fill(
            segmentChrome.backgroundStyle
          )
        }
      }
      .foregroundStyle(
        isSelected ? segmentChrome.contentBackgroundStyle : segmentChrome.foregroundStyle
      )
      .drawMetadata(.init(opacity: segmentChrome.opacity))
  }
}

@MainActor
@ViewBuilder
private func radioGroupRow(
  label: String,
  isSelected: Bool,
  isFocused: Bool,
  isEnabled: Bool,
  styleEnvironment: StyleEnvironmentSnapshot
) -> some View {
  let rowChrome = styleEnvironment.rowChrome(
    isEnabled: isEnabled,
    isFocused: isFocused,
    isSelected: isFocused
  )
  let glyphs = styleEnvironment.chromeGlyphs
  let row = makeControlFocusRow(
    glyphs: glyphs,
    showsRail: isSelected,
    railStyle: isFocused ? rowChrome.borderStyle : AnyShapeStyle(.separator),
    isHighlighted: isSelected && isFocused,
    backgroundStyle: rowChrome.backgroundStyle,
    asciiMarker: ChromeGlyphs.standard(for: .ascii).focusRail,
    reservesRailSpaceWhenHidden: true
  ) {
    Text(isSelected ? glyphs.radioOn : glyphs.radioOff)
      .foregroundStyle(
        isSelected
          ? (isFocused ? rowChrome.borderStyle : AnyShapeStyle(.separator))
          : AnyShapeStyle(.separator)
      )
    Text(label)
      .controlStateCue(styleEnvironment, isEnabled: isEnabled)
      .foregroundStyle(rowChrome.foregroundStyle)
    Spacer(minLength: 0)
  }
  .drawMetadata(.init(opacity: rowChrome.opacity))

  row
}
