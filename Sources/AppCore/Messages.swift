import Foundation
import HelperProtocol

/// What to tell the user when something fails.
public func polishMessage(_ error: HelperError) -> String {
    switch error {
    case .unavailable:
        return "Brak połączenia z pomocnikiem. Uruchom program ponownie lub zainstaluj pomocnika jeszcze raz."
    case .localFile:
        return "Nie można otworzyć pliku na Macu."
    case .code(let code):
        switch code {
        case .notAllowed: return "To urządzenie nie jest obsługiwane. Program działa tylko z zewnętrznymi nośnikami."
        case .hibernated:
            return "Windows nie zamknął tego nośnika do końca (hibernacja lub szybkie uruchamianie). "
                + "W Windows wyłącz szybkie uruchamianie albo wybierz „Uruchom ponownie”, wysuń nośnik bezpiecznie i spróbuj jeszcze raz."
        case .busy: return "Nośnik jest używany przez inny program. Zamknij otwarte z niego pliki i spróbuj ponownie."
        case .notFound: return "Nie znaleziono pliku lub folderu."
        case .exists: return "Element o tej nazwie już istnieje."
        case .invalidName: return "Tej nazwy nie przyjmie Windows."
        case .noSpace: return "Za mało wolnego miejsca na nośniku."
        case .notEmpty: return "Folder nie jest pusty."
        case .deviceGone: return "Nośnik został odłączony."
        case .cancelled: return "Anulowano."
        case .io: return "Błąd odczytu lub zapisu na nośniku."
        case .badRequest: return "Nieprawidłowe polecenie."
        case .unclean:
            return "Windows nie zamknął poprawnie tego nośnika (wyjęto go bez „Bezpiecznego usuwania sprzętu”). "
                + "Najbezpieczniej podłącz go do Windowsa i wysuń poprawnie. Możesz też naprawić go tutaj — "
                + "zmiany, których Windows nie zdążył dokończyć, zostaną wtedy odrzucone."
        }
    }
}

public func polishMessage(for error: Error) -> String {
    polishMessage((error as? HelperError) ?? .unavailable)
}

public func polishMessage(_ problem: NameProblem, name: String) -> String {
    let why: String
    switch problem {
    case .empty: why = "nazwa jest pusta"
    case .forbiddenCharacter(let c): why = "zawiera znak „\(c)”"
    case .trailingDotOrSpace: why = "kończy się kropką lub spacją"
    case .reserved: why = "to nazwa zastrzeżona w Windows"
    case .tooLong: why = "jest dłuższa niż 255 znaków"
    }
    return "Nazwy „\(name)” nie przyjmie Windows: \(why)."
}

public func formatBytes(_ n: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file)
}
