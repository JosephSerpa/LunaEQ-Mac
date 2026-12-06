import Foundation

/// Registro simple a la salida estándar (scripts/dev-loop.sh lo guarda en run.log).
func lunaLog(_ message: @autoclosure () -> String) {
    let line = "[LunaEQ \(Date().formatted(date: .omitted, time: .standard))] \(message())\n"
    FileHandle.standardOutput.write(Data(line.utf8))
}
