import UIKit
import NibEditing

/// The "Lasso Tool" popover, in the same opaque tool popover as the pen
/// (`PopoverPage`): a centred title, "Lasso Type" with Rectangular and Freehand tiles, then
/// "Included in Selection" with eight rows.
/// Equations has no object type in Nib yet and Tape is its own tool; both switches are kept and read
/// by the lasso filter (`LassoFilter`). Align Objects lives in the More panel.
final class LassoOptionsPage: PopoverPage {
    private var options: LassoOptions
    private let onChange: (LassoOptions) -> Void

    init(options: LassoOptions, onChange: @escaping (LassoOptions) -> Void) {
        self.options = options
        self.onChange = onChange
        super.init(nibName: nil, bundle: nil)
        title = "Lasso Tool"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func build() {
        stack.addArrangedSubview(section("Lasso Type"))
        let modes: [(LassoOptions.Mode, String)] = [(.rectangular, "lassoRect"), (.freehand, "lasso")]
        let tiles = modes.map { mode, symbol in
            tile(symbol: symbol, title: mode.title, id: "lasso.type.\(mode.rawValue)", selected: options.mode == mode) { [weak self] in
                guard let self, options.mode != mode else { return }
                options.mode = mode
                onChange(options)
                rebuild()
            }
        }
        let row = UIStackView(arrangedSubviews: tiles)
        row.distribution = .fillEqually
        row.spacing = 12
        stack.addArrangedSubview(row)
        stack.setCustomSpacing(18, after: row)

        stack.addArrangedSubview(section("Included in Selection"))
        typealias Row = (String, String, WritableKeyPath<LassoFilter, Bool>)
        let rows: [Row] = [
            ("Handwriting", "lasso.handwriting", \.handwriting),
            ("Images", "lasso.images", \.images),
            ("Shapes", "lasso.shapes", \.shapes),
            ("Arrows", "lasso.arrows", \.arrows),
            ("Text Boxes", "lasso.textBoxes", \.textBoxes),
            ("Equations", "lasso.equations", \.equations),
            ("Tape", "lasso.tape", \.tape),
            ("Sticky Notes", "lasso.stickyNotes", \.stickyNotes),
        ]
        stack.addArrangedSubview(card(rows.map { title, id, key in
            switchRow(title: title, id: id, isOn: options.filter[keyPath: key]) { [weak self] on in
                guard let self else { return }
                options.filter[keyPath: key] = on
                onChange(options)
            }
        }))
    }
}
