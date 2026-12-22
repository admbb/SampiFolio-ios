import UIKit
import SFMath
import SFUIKitDesign

/// Scientific & symbolic calculus sheet backed by Rust `sf-math` (zero SwiftUI).
public final class CalculatorPanelViewController: UIViewController {
    private let inputField = UITextField()
    private let outputLabel = UILabel()

    public override func viewDidLoad() {
        super.viewDidLoad()
        title = "Rust 数学计算器"
        view.backgroundColor = .systemGroupedBackground

        inputField.placeholder = "例如: x^3 - 3x"
        inputField.text = "x^3 - 3*x"
        inputField.borderStyle = .roundedRect
        inputField.autocapitalizationType = .none
        inputField.autocorrectionType = .no

        outputLabel.numberOfLines = 0
        outputLabel.font = .monospacedSystemFont(ofSize: 18, weight: .medium)
        outputLabel.text = "选择计算操作"

        let btnRow = UIStackView()
        btnRow.spacing = 8
        btnRow.distribution = .fillEqually
        let ops: [(String, Int32)] = [("化简", 0), ("求导", 3), ("二阶导", 4), ("展开", 2)]
        for (label, op) in ops {
            let btn = UIButton(type: .system)
            btn.setTitle(label, for: .normal)
            btn.backgroundColor = SFDesignTokens.accentBlue
            btn.setTitleColor(.white, for: .normal)
            btn.layer.cornerRadius = 10
            btn.heightAnchor.constraint(equalToConstant: 44).isActive = true
            btn.addAction(UIAction { [weak self] _ in
                self?.runCalc(op: op)
            }, for: .touchUpInside)
            btnRow.addArrangedSubview(btn)
        }

        let stack = UIStackView(arrangedSubviews: [inputField, btnRow, outputLabel])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])
    }

    private func runCalc(op: Int32) {
        let expr = inputField.text ?? ""
        switch RustMathBridge.calculate(expr, op: op) {
        case .success(let val):
            outputLabel.textColor = .label
            outputLabel.text = "= \(val)"
        case .failure(let err):
            outputLabel.textColor = .systemRed
            outputLabel.text = "错误: \(err)"
        }
    }
}
