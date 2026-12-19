# NTFS Manager Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Aplikacja macOS (okno + ikona w górnym pasku), która formatuje nośniki zewnętrzne do NTFS oraz wgrywa, zgrywa i usuwa na nich pliki, bez hasła po jednorazowej instalacji.

**Architecture:** Silnik ntfs-3g (biblioteka statyczna + `mkntfs`) zbudowany bez FUSE. Cienka warstwa C (`CNTFSShim`) wystawia mały, czysty interfejs, na którym stoi `NTFSCore` w Swifcie. Demon `ntfshelperd` (root, launchd) jako jedyny dotyka urządzeń i rozmawia z aplikacją SwiftUI przez gniazdo Unix (JSON w liniach, deskryptory plików przez SCM_RIGHTS).

**Tech Stack:** Swift 6.4, SwiftUI, SwiftPM (bez Xcode), C, ntfs-3g/ntfsprogs, DiskArbitration, launchd, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-19-ntfs-manager-design.md`

## Global Constraints

- macOS 27.2, arm64, tylko Command Line Tools; wszystko buduje się przez `swift build` i skrypty w `scripts/`.
- Podpis ad-hoc (`codesign -s -`). Licencja całości: GPL-2.0-or-later (plik `LICENSE`).
- Wersja ntfs-3g przypięta w `scripts/fetch-ntfs3g.sh` razem z sumą SHA-256 paczki; budowa z `./configure --disable-ntfs-3g` (bez FUSE).
- Tylko `ntfshelperd` otwiera urządzenia. Nigdy nie otwiera ścieżek Maca: dostaje gotowe deskryptory.
- Każda operacja pomocnika zaczyna się od sprawdzenia urządzenia przez `DevicePolicy`. Dozwolone: fizyczne nośniki zewnętrzne. Nigdy: wewnętrzne, startowe, obrazy dysków (poza testami, przez wstrzykniętą politykę).
- Gniazdo: `/var/run/ntfsmanager.sock`, właściciel = użytkownik instalujący, prawa 600; pomocnik odrzuca połączenia o innym uid (`getpeereid`).
- Wolumin zamykany po serii operacji i po 2 s bezczynności.
- Interfejs po polsku. Usuwanie trwałe, z potwierdzeniem.
- Nazwy odrzucane: znaki `\ / : * ? " < > |`, kropka lub spacja na końcu, CON, PRN, AUX, NUL, COM1–9, LPT1–9 (bez względu na wielkość liter i rozszerzenie).
- Przy wgrywaniu pomijane: `._*`, `.DS_Store`.
- Format: cały nośnik, jedna partycja; MBR do 2 TB, GPT powyżej; szybki format, klaster 4096.
- Repozytorium git lokalne (`git init` w Task 1), commit po każdym zadaniu, bez zdalnego.

## Review Focus

1. **Nośnik wyjęty w trakcie operacji** — pomocnik zwraca błąd `deviceGone`, nie zawiesza się i nie pada; aplikacja usuwa urządzenie z listy. Test w Task 5.
2. **Brak miejsca w połowie wgrywania** — operacja kończy się `noSpace`, częściowy plik znika z nośnika. Test w Task 3.
3. **Kolizja nazw różniących się tylko wielkością liter** (`Raport.pdf` vs `raport.pdf`) — traktowana jako ten sam plik (`exists`), bo NTFS w Windows nie rozróżnia wielkości liter. Test w Task 3.
4. **Numer urządzenia zmienia właściciela** (`disk4` to po chwili inny dysk) — polityka sprawdzana przy każdym żądaniu, nie raz na sesję; sesja zamykana, gdy urządzenie znika. Test w Task 5.
5. **Pomocnik nie działa albo jest w innej wersji** — aplikacja pokazuje ekran instalacji zamiast pustej listy lub zawieszenia. Test w Task 7.

---

## Struktura plików

```
scripts/fetch-ntfs3g.sh        pobranie i weryfikacja paczki ntfs-3g
scripts/build-engine.sh        budowa → build/engine/{lib,include,sbin}
scripts/make-app.sh            złożenie i podpis NTFS Manager.app
Package.swift
Sources/CNTFSShim/             C: shim.c, include/ntfs_shim.h
Sources/NTFSCore/              Swift: Volume, VolumeError, RecursiveRemove
Sources/HelperProtocol/        Swift: Messages, WindowsName, SocketIO (ramki + SCM_RIGHTS)
Sources/HelperDaemon/          Swift (biblioteka): Server, DevicePolicy, VolumeSession, Formatter, DiskUtil
Sources/ntfshelperd/           main.swift (cienki)
Sources/AppCore/               Swift (biblioteka): HelperClient, DeviceMonitor, BrowserModel, TransferQueue, HelperInstaller
Sources/NTFSManager/           SwiftUI: App, MenuBarView, MainWindow, FileListView, FormatSheet, InstallView
Resources/                     Info.plist, com.ntfsmanager.helper.plist, ikona
Tests/NTFSCoreTests/  Tests/HelperProtocolTests/  Tests/HelperDaemonTests/  Tests/AppCoreTests/
Tests/Support/TestImage.swift  tworzenie obrazów NTFS, weryfikacja przez macOS
```

---

### Task 1: Silnik ntfs-3g buduje się na macOS (bramka wykonalności)

**Files:**
- Create: `scripts/fetch-ntfs3g.sh`, `scripts/build-engine.sh`, `.gitignore`, `LICENSE`, `Package.swift`
- Test: `scripts/smoke-engine.sh`

**Interfaces:**
- Produces: `build/engine/lib/libntfs-3g.a`, `build/engine/include/ntfs-3g/*.h`, `build/engine/sbin/mkntfs`; pusty pakiet SwiftPM, w którym działa `swift test`.

- [ ] **Step 1:** `git init`; `.gitignore` z `build/`, `.build/`, `vendor/`.
- [ ] **Step 2:** `fetch-ntfs3g.sh`: pobiera oficjalną paczkę wydania `ntfs-3g_ntfsprogs` (aktualna stabilna wersja z tuxera.com / GitHub tuxera/ntfs-3g) do `vendor/`. Przy pierwszym pobraniu policz SHA-256, wpisz na stałe do skryptu; skrypt kończy się błędem przy niezgodności.
- [ ] **Step 3:** `build-engine.sh`: `./configure --disable-ntfs-3g --enable-static --disable-shared --disable-ldconfig --prefix=$PWD/build/engine`, `make`, `make install`. Poprawki pod macOS jako pliki `scripts/patches/*.patch`, nie ręczne edycje.
- [ ] **Step 4:** `smoke-engine.sh`: tworzy plik 64 MB (`mkfile`), `mkntfs -F -Q -L TEST -c 4096`, potem `hdiutil attach -readonly` i sprawdzenie, że macOS podpina wolumin o nazwie `TEST`; odpięcie. Run: `scripts/smoke-engine.sh` → `OK`.
- [ ] **Step 5:** `Package.swift` z jednym pustym celem i testem `import Testing`; Run: `swift test` → 1 test passed. Jeśli Swift Testing nie działa bez Xcode, testy stają się celem wykonywalnym `ntfsm-tests` z własnym `main` i kodem wyjścia; odnotuj to w `Package.swift`.
- [ ] **Step 6:** Commit.

**Bramka:** jeśli nie buduje się ani biblioteka, ani `mkntfs`, STOP i powrót do rozmowy z użytkownikiem (spec, „Ryzyka”).

### Task 2: `CNTFSShim` — interfejs C nad libntfs-3g

**Files:**
- Create: `Sources/CNTFSShim/include/ntfs_shim.h`, `Sources/CNTFSShim/shim.c`
- Modify: `Package.swift` (cel C z `-Ibuild/engine/include`, linkowanie `build/engine/lib/libntfs-3g.a`)
- Test: `Tests/NTFSCoreTests/ShimTests.swift`, `Tests/Support/TestImage.swift`

**Interfaces:**
- Produces (wszystkie zwracają 0 albo kod `NM_E*`):

```c
enum { NM_OK=0, NM_ENOENT, NM_EEXIST, NM_ENOSPC, NM_ENOTEMPTY, NM_EHIBERNATED,
       NM_EBUSY, NM_EDEVICE, NM_EINVAL, NM_EIO };
typedef struct nm_volume nm_volume;
typedef struct nm_file nm_file;
typedef struct { char label[256]; uint64_t total_bytes, free_bytes; int readonly; } nm_volinfo;
typedef struct { const char *name; int is_dir; uint64_t size; int64_t mtime_unix; } nm_entry;
typedef int (*nm_list_cb)(const nm_entry *e, void *ctx);   /* !=0 przerywa */

int nm_open(const char *device, int readonly, nm_volume **out);
int nm_close(nm_volume *v);                 /* pełny zrzut na nośnik */
int nm_info(nm_volume *v, nm_volinfo *out);
int nm_list(nm_volume *v, const char *path, nm_list_cb cb, void *ctx);
int nm_stat(nm_volume *v, const char *path, nm_entry *out);
int nm_mkdir(nm_volume *v, const char *path);
int nm_remove(nm_volume *v, const char *path);      /* plik lub pusty folder */
int nm_rename(nm_volume *v, const char *from, const char *to);
int nm_create(nm_volume *v, const char *path, nm_file **out);   /* NM_EEXIST gdy jest */
int nm_open_file(nm_volume *v, const char *path, nm_file **out);
int64_t nm_write(nm_file *f, const void *buf, size_t len, uint64_t off); /* <0: -NM_E* */
int64_t nm_read(nm_file *f, void *buf, size_t len, uint64_t off);
int nm_close_file(nm_file *f);              /* ustawia mtime na teraz */
```

- `TestImage` (Swift, dla testów): `static func make(sizeMB: Int, label: String) throws -> URL` (plik + `mkntfs`), `func macOSRead(_ image: URL, _ body: (URL) throws -> Void) throws` (podpina przez `hdiutil attach -readonly`, przekazuje punkt montowania, odpina).

Ścieżki: UTF-8, separator `/`, od korzenia (`/Zdjęcia/a.jpg`). Wyszukiwanie nazw bez rozróżniania wielkości liter (domyślne zachowanie ntfs-3g z tablicą upcase). `nm_open` zwraca `NM_EHIBERNATED` dla woluminu zahibernowanego; niepoprawne odłączenie obsługuje jak ntfs-3g (flaga `NTFS_MNT_RECOVER`).

- [ ] **Step 1: Testy (failing)** w `ShimTests.swift`:
  - `openFreshVolume`: `nm_open` → 0, `nm_info.label == "TEST"`, `free_bytes < total_bytes`.
  - `createWriteReadBack`: utwórz `/zażółć gęślą jaźń.txt` z 1 MB losowych danych, `nm_close`, potem `TestImage.macOSRead` → SHA-256 pliku widzianego przez macOS równe źródłu.
  - `listShowsEntries`: po `nm_mkdir("/A")` i pliku `/A/b.bin` `nm_list("/A")` daje dokładnie `b.bin`, `is_dir==0`, poprawny rozmiar.
  - `removeAndRename`: `nm_rename`, `nm_remove`; `nm_remove` na niepustym folderze → `NM_ENOTEMPTY`; brakujący plik → `NM_ENOENT`.
  - `caseInsensitiveCollision` (Review Focus 3): po `/Raport.pdf` wywołanie `nm_create("/raport.pdf")` → `NM_EEXIST`.
  - `outOfSpace` (Review Focus 2): na obrazie 16 MB zapis 32 MB kończy się `-NM_ENOSPC`.
- [ ] **Step 2:** Run `swift test --filter ShimTests` → FAIL (brak symboli).
- [ ] **Step 3:** Implementacja `shim.c` na `ntfs_mount`, `ntfs_pathname_to_inode`, `ntfs_readdir`, `ntfs_create`, `ntfs_delete`, `ntfs_link`+`ntfs_delete` (rename), `ntfs_attr_pread/pwrite`, `ntfs_umount`. Mapowanie `errno` → `NM_E*` w jednej funkcji.
- [ ] **Step 4:** Run `swift test --filter ShimTests` → PASS.
- [ ] **Step 5:** Commit.

### Task 3: `NTFSCore` — operacje w Swifcie

**Files:**
- Create: `Sources/NTFSCore/Volume.swift`, `VolumeError.swift`, `RecursiveRemove.swift`
- Test: `Tests/NTFSCoreTests/VolumeTests.swift`

**Interfaces:**
- Consumes: `CNTFSShim` (Task 2), `WindowsName` powstaje w Task 4, więc walidacja nazw NIE jest tutaj.
- Produces:

```swift
public enum VolumeError: Error, Equatable {
  case notFound, exists, noSpace, notEmpty, hibernated, busy, deviceGone, invalid, io, cancelled }
public struct Entry: Equatable, Sendable { public let name: String; public let isDirectory: Bool
  public let size: UInt64; public let modified: Date }
public struct VolumeInfo: Sendable { public let label: String; public let totalBytes, freeBytes: UInt64 }
public final class Volume {
  public init(device: String, readOnly: Bool = false) throws
  public func close() throws
  public func info() throws -> VolumeInfo
  public func list(_ path: String) throws -> [Entry]          // foldery pierwsze, potem alfabetycznie
  public func makeDirectory(_ path: String) throws
  public func rename(_ from: String, to: String) throws
  public func remove(_ path: String, isCancelled: () -> Bool = { false }) throws   // rekurencyjnie
  public func write(to path: String, from fd: Int32, size: UInt64, replace: Bool,
                    progress: (UInt64) -> Void, isCancelled: () -> Bool) throws
  public func read(_ path: String, to fd: Int32,
                   progress: (UInt64) -> Void, isCancelled: () -> Bool) throws
}
```

Bufor kopiowania 1 MiB. `write`: przy błędzie lub anulowaniu częściowy plik jest usuwany; `replace: true` usuwa istniejący cel przed zapisem.

- [ ] **Step 1: Testy (failing):**
  - `uploadRoundTrip`: 5 MB przez `write(to:from:)` z deskryptora pliku tymczasowego; po `close()` suma przez `TestImage.macOSRead` zgodna; `progress` rośnie monotonicznie do rozmiaru.
  - `downloadRoundTrip`: `read(_:to:)` do pliku tymczasowego, sumy zgodne.
  - `recursiveRemove`: drzewo 3 poziomy, 200 plików → po `remove("/drzewo")` `list("/")` puste.
  - `noSpaceCleansPartial` (Review Focus 2): obraz 16 MB, wgranie 32 MB → `VolumeError.noSpace`, a `list("/")` nie zawiera pliku.
  - `cancelCleansPartial`: `isCancelled` zwraca true po pierwszym buforze → `.cancelled`, pliku brak.
  - `existsWithoutReplace`: drugi `write` z `replace: false` → `.exists`; z `true` → nowa zawartość.
  - `largeFile` (oznaczony jako wolny, uruchamiany `NTFSM_SLOW=1`): plik rzadki 4,5 GB na obrazie 6 GB, rozmiar zgodny przez macOS.
- [ ] **Step 2:** Run `swift test --filter VolumeTests` → FAIL.
- [ ] **Step 3:** Implementacja.
- [ ] **Step 4:** Run → PASS. Dodatkowo `NTFSM_SLOW=1 swift test --filter largeFile` → PASS.
- [ ] **Step 5:** Commit.

### Task 4: `HelperProtocol` — komunikaty, nazwy Windows, gniazdo

**Files:**
- Create: `Sources/HelperProtocol/Messages.swift`, `WindowsName.swift`, `SocketIO.swift`
- Test: `Tests/HelperProtocolTests/*.swift`

**Interfaces:**
- Produces:

```swift
public let helperSocketPath = "/var/run/ntfsmanager.sock"
public enum Op: String, Codable { case hello, info, list, mkdir, rename, remove, upload, download,
                                  cancel, format, eject }
public struct Request: Codable { public var id: Int; public var op: Op
  public var device: String?      // "disk4s1"; dla format: cały dysk "disk4"
  public var path: String?; public var newPath: String?
  public var size: UInt64?; public var replace: Bool?
  public var label: String?; public var targetId: Int? }   // targetId: cancel
public enum ErrorCode: String, Codable { case notAllowed, hibernated, busy, notFound, exists,
  invalidName, noSpace, notEmpty, deviceGone, cancelled, io, badRequest }
public struct Response: Codable { public var id: Int
  public var ok: Bool?            // nil = komunikat postępu
  public var error: ErrorCode?; public var message: String?
  public var progressBytes: UInt64?
  public var buildId: String?     // hello
  public var info: VolumeInfoDTO?; public var entries: [EntryDTO]?
  public var device: String? }    // format: nowa partycja, np. "disk4s1"
public enum NameProblem: Equatable { case empty, forbiddenCharacter(Character), trailingDotOrSpace,
                                     reserved, tooLong }   // > 255 jednostek UTF-16
public enum WindowsName { public static func problem(in name: String) -> NameProblem?
                          public static func isMacJunk(_ name: String) -> Bool }
public final class Channel {      // jedna linia JSON = jeden komunikat
  public init(fd: Int32)
  public func send<T: Encodable>(_ m: T, passing fd: Int32? = nil) throws
  public func receive<T: Decodable>(_ t: T.Type) throws -> (T, Int32?)   // fd z SCM_RIGHTS
  public var peerUID: uid_t { get throws } }
```

`upload` i `download` wymagają dołączonego deskryptora. Etykieta w `format`: 1–32 znaki, bez znaków zakazanych w nazwach.

- [ ] **Step 1: Testy (failing):** `WindowsName`: każdy z `\ / : * ? " < > |` → `.forbiddenCharacter`; `"a."`, `"a "` → `.trailingDotOrSpace`; `"con"`, `"COM1.txt"`, `"lpt9"` → `.reserved`; `"zażółć.txt"`, `"COM10"`, `".ukryty"` → nil; `isMacJunk("._x")`, `isMacJunk(".DS_Store")` → true. `Channel`: przez `socketpair` komunikat `Request` wraca identyczny; deskryptor przekazany z `upload` pozwala odczytać ten sam plik; `peerUID == getuid()`; dwie linie wysłane naraz odbierane osobno.
- [ ] **Step 2:** Run `swift test --filter HelperProtocolTests` → FAIL.
- [ ] **Step 3:** Implementacja.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit.

### Task 5: `HelperDaemon` — serwer, polityka urządzeń, sesje

**Files:**
- Create: `Sources/HelperDaemon/Server.swift`, `DevicePolicy.swift`, `VolumeSession.swift`, `DiskUtil.swift`, `Sources/ntfshelperd/main.swift`
- Test: `Tests/HelperDaemonTests/ServerTests.swift`, `DevicePolicyTests.swift`

**Interfaces:**
- Consumes: `Volume` (Task 3), `Channel`, `Request`, `Response`, `WindowsName` (Task 4).
- Produces:

```swift
public protocol DevicePolicy: Sendable {
  func resolve(_ device: String) -> String?   // ścieżka do otwarcia albo nil = odmowa
}
public struct ExternalDiskPolicy: DevicePolicy { public init() }   // DiskArbitration
public struct DiskFacts { var isInternal, isWhole, isVirtual, isBootOrSystem: Bool }
public func isAllowed(_ f: DiskFacts) -> Bool   // czysta funkcja, testowalna
public protocol DiskTool: Sendable {            // nad /usr/sbin/diskutil
  func unmount(_ device: String) throws         // zajęty → VolumeError.busy
  func eject(_ wholeDisk: String) throws }
public final class Server {
  public init(socketPath: String, allowedUID: uid_t, policy: DevicePolicy, disks: DiskTool,
              idleClose: Duration = .seconds(2), buildId: String)
  public func run() throws -> Never
  public func start() throws      // do testów: wątek w tle
  public func stop() }
```

`ExternalDiskPolicy.resolve` zwraca `/dev/rdiskNsM` tylko gdy `isAllowed`: `!isInternal && !isVirtual && !isBootOrSystem`. Wywoływana przy KAŻDYM żądaniu. `VolumeSession`: jeden otwarty `Volume` na urządzenie, kolejka szeregowa, zamknięcie po `idleClose` bez żądań; przed pierwszym otwarciem `disks.unmount`. Żądania na jednym połączeniu obsługiwane po kolei, poza `cancel`, które ustawia flagę dla `targetId`. Nazwy w `mkdir`, `rename`, `upload` sprawdzane przez `WindowsName` → `invalidName`. `main.swift`: `Server(socketPath: helperSocketPath, allowedUID:` z argumentu `--uid`, `ExternalDiskPolicy()`, …`)`, po `bind` robi `chown` na uid i `chmod 600`.

- [ ] **Step 1: Testy (failing)** — serwer w procesie testu, gniazdo w katalogu tymczasowym, polityka testowa mapująca `"img1"` na plik obrazu, `DiskTool` atrapa:
  - `helloReturnsBuildId`.
  - `listUploadDownloadRemove`: pełny cykl przez `Channel`; sumy zgodne; komunikaty postępu przed końcowym `ok`.
  - `policyDenies`: urządzenie spoza polityki → `notAllowed` dla każdej z operacji `list, upload, remove, format, eject`.
  - `policyCheckedEveryRequest` (Review Focus 4): polityka pozwala, potem odmawia → drugie żądanie `notAllowed`, a sesja jest zamknięta.
  - `deviceGoneMidOperation` (Review Focus 1): polityka testowa kieruje na urządzenie obrazu podpiętego `hdiutil attach -nomount`; w trakcie `upload` test odłącza je przez `hdiutil detach -force` → odpowiedź `deviceGone` lub `io` w ciągu 10 s, kolejne `hello` nadal działa.
  - `rejectsOtherUID`: serwer z `allowedUID: getuid()+1` zamyka połączenie bez odpowiedzi.
  - `invalidNameRejected`: `mkdir` z `"a:b"` → `invalidName`.
  - `idleCloseFlushes`: po `upload` i 3 s oczekiwania `TestImage.macOSRead` widzi plik bez żadnego `eject`.
  - `cancelUpload`: `cancel` w trakcie → `cancelled`, pliku brak.
  - `busyUnmount`: atrapa `DiskTool.unmount` rzuca `.busy` → odpowiedź `busy`, wolumin nieotwarty.
  - `DevicePolicyTests`: tabela `DiskFacts` → `isAllowed` (wewnętrzny, wirtualny, startowy → false; zewnętrzny „niewymienny” → true).
- [ ] **Step 2:** Run `swift test --filter HelperDaemonTests` → FAIL.
- [ ] **Step 3:** Implementacja.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit.

### Task 6: Formatowanie

**Files:**
- Create: `Sources/HelperDaemon/Formatter.swift`
- Modify: `Sources/HelperDaemon/Server.swift` (obsługa `format`), `DiskUtil.swift`
- Test: `Tests/HelperDaemonTests/FormatterTests.swift`

**Interfaces:**
- Consumes: `DiskTool`, `DevicePolicy`.
- Produces:

```swift
public enum PartitionScheme: String { case mbr = "MBR", gpt = "GPT" }
public func scheme(forDiskBytes n: UInt64) -> PartitionScheme   // <= 2 TB (2_199_023_255_552) → .mbr
public struct Formatter { public init(disks: DiskTool, mkntfsPath: String)
  public func format(wholeDisk: String, label: String) throws -> String }  // zwraca "diskNsM"
// DiskTool rozszerzony o:
//   func unmountDisk(_ wholeDisk: String) throws
//   func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String  // nowa partycja
//   func sizeBytes(_ wholeDisk: String) throws -> UInt64
```

`partition`: `diskutil partitionDisk <disk> 1 <MBR|GPT> ExFAT NTFSTMP R`, potem `diskutil unmount` nowej partycji; identyfikator partycji odczytany z `diskutil list -plist`. Typ partycji ExFAT jest tym samym co NTFS (0x07 w MBR, Microsoft Basic Data w GPT), więc osobna zmiana typu nie jest potrzebna. Potem `mkntfs -Q -c 4096 -L <label> /dev/rdiskNsM`. `mkntfsPath` w zainstalowanej wersji: obok pomocnika w `/Library/PrivilegedHelperTools/ntfsmanager-mkntfs`.

- [ ] **Step 1: Testy (failing):** `schemeBoundary` (2 TB → mbr, 2 TB + 1 → gpt). `formatsAttachedImage`: obraz 256 MB podpięty `hdiutil attach -nomount` (urządzenie należy do użytkownika), `Formatter.format(wholeDisk:label:"PENDRIVE")` z prawdziwym `diskutil` → zwrócona partycja istnieje; `diskutil info` podaje typ partycji Windows_NTFS/0x07; po podpięciu przez macOS wolumin nazywa się `PENDRIVE`; `Volume` otwiera go i `list("/")` jest puste. `formatDeniedByPolicy`: przez serwer → `notAllowed`. `badLabel`: 33 znaki lub `a:b` → `badRequest`.
- [ ] **Step 2:** Run `swift test --filter FormatterTests` → FAIL.
- [ ] **Step 3:** Implementacja.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit.

### Task 7: `AppCore` — klient, urządzenia, model okna, instalator

**Files:**
- Create: `Sources/AppCore/HelperClient.swift`, `DeviceMonitor.swift`, `BrowserModel.swift`, `TransferQueue.swift`, `HelperInstaller.swift`
- Test: `Tests/AppCoreTests/*.swift`

**Interfaces:**
- Consumes: `HelperProtocol`; w testach `Server` z Task 5.
- Produces:

```swift
public enum HelperState: Equatable { case ready, notInstalled, versionMismatch }
public actor HelperClient { public init(socketPath: String = helperSocketPath, expectedBuildId: String)
  public func state() async -> HelperState
  public func info(_ dev: String) async throws -> VolumeInfoDTO
  public func list(_ dev: String, _ path: String) async throws -> [EntryDTO]
  public func makeDirectory(_ dev: String, _ path: String) async throws
  public func rename(_ dev: String, _ from: String, to: String) async throws
  public func remove(_ dev: String, _ path: String) async throws
  public func upload(_ dev: String, local: URL, to path: String, replace: Bool,
                     progress: @Sendable (UInt64) -> Void) async throws   // anulowanie: Task.cancel
  public func download(_ dev: String, _ path: String, to local: URL,
                       progress: @Sendable (UInt64) -> Void) async throws
  public func format(wholeDisk: String, label: String) async throws -> String
  public func eject(_ dev: String) async throws }
public struct Device: Identifiable, Equatable, Sendable { public let id: String   // "disk4s1" lub "disk4"
  public let wholeDisk: String; public let name: String; public let vendor: String
  public let sizeBytes: UInt64; public let isNTFS: Bool }
@MainActor @Observable public final class DeviceMonitor { public private(set) var devices: [Device]
  public func start() }       // DiskArbitration: pojawienie się / zniknięcie / zmiana
@MainActor @Observable public final class BrowserModel {
  public init(device: Device, client: HelperClient)
  public private(set) var path: String; public private(set) var entries: [EntryDTO]
  public private(set) var error: String?       // komunikat po polsku
  public func open(_ entry: EntryDTO) async; public func goUp() async; public func reload() async
  public func delete(_ entries: [EntryDTO]) async
  public func newFolder(_ name: String) async; public func rename(_ e: EntryDTO, to: String) async }
public enum ConflictChoice { case replace, skip, keepBoth }
@MainActor @Observable public final class TransferQueue {
  public private(set) var current: (name: String, done: UInt64, total: UInt64)?
  public var onConflict: (String) async -> ConflictChoice
  public func upload(_ urls: [URL], to dev: Device, folder: String) async   // foldery rozwijane tutaj
  public func download(_ entries: [EntryDTO], from dev: Device, folder: String, to dir: URL) async
  public func cancel() }
public enum HelperInstaller { public static func install() throws; public static func uninstall() throws }
```

`DeviceMonitor` pokazuje te same urządzenia, które przepuszcza `isAllowed`; nośnik bez NTFS jako cały dysk z `isNTFS == false`. `TransferQueue.upload` pomija `WindowsName.isMacJunk`, sprawdza `WindowsName.problem` przed wysłaniem i tworzy foldery przez `makeDirectory`; `keepBoth` dopisuje ` (2)`, ` (3)`… przed rozszerzeniem. `HelperInstaller.install` uruchamia jeden skrypt przez `osascript … with administrator privileges`: kopiuje `ntfshelperd` i `mkntfs` do `/Library/PrivilegedHelperTools/`, zapisuje `/Library/LaunchDaemons/com.ntfsmanager.helper.plist` (z `--uid <uid>`, `RunAtLoad`, `KeepAlive`), `launchctl bootstrap system`. `uninstall` odwrotnie. Tłumaczenie `ErrorCode` → komunikat po polsku w jednym miejscu (`BrowserModel`/wspólna funkcja `polishMessage(_:)`); dla `hibernated`: instrukcja wyłączenia szybkiego uruchamiania w Windows.

- [ ] **Step 1: Testy (failing)** — z prawdziwym `Server` na gnieździe tymczasowym i obrazie:
  - `stateNotInstalled` (Review Focus 5): brak gniazda → `.notInstalled` w < 2 s.
  - `stateVersionMismatch` (Review Focus 5): serwer z innym `buildId` → `.versionMismatch`.
  - `uploadFolderTree`: katalog z podkatalogami, `.DS_Store` i `._x` → na obrazie jest drzewo bez tych dwóch plików (sprawdzone przez macOS).
  - `conflictKeepBoth`: drugie wgranie `a.txt` z `.keepBoth` → `a (2).txt`.
  - `invalidNameSkippedWithError`: plik `a:b.txt` nie jest wysyłany, kolejka zgłasza błąd i kontynuuje z następnymi.
  - `downloadTree`: zgranie folderu daje identyczne sumy.
  - `browserNavigation`: `open` folderu zmienia `path`, `goUp` wraca, `delete` usuwa i odświeża.
  - `cancelTransfer`: `cancel()` w trakcie → `current == nil`, pliku na obrazie brak.
- [ ] **Step 2:** Run `swift test --filter AppCoreTests` → FAIL.
- [ ] **Step 3:** Implementacja.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit.

### Task 8: Interfejs SwiftUI i paczka `.app`

**Files:**
- Create: `Sources/NTFSManager/NTFSManagerApp.swift`, `MenuBarView.swift`, `MainWindow.swift`, `FileListView.swift`, `FormatSheet.swift`, `InstallView.swift`, `Resources/Info.plist`, `Resources/com.ntfsmanager.helper.plist`, `scripts/make-app.sh`, `README.md`

**Interfaces:**
- Consumes: wszystko z `AppCore` (Task 7).
- Produces: `build/NTFS Manager.app` (zawiera `Contents/MacOS/NTFSManager`, `Contents/Resources/ntfshelperd`, `Contents/Resources/mkntfs`).

Układ według szkicu w specyfikacji. Szczegóły, które specyfikacja ustala:
- `MenuBarExtra` z symbolem `externaldrive.fill`; lista urządzeń (NTFS: nazwa, rozmiar, wolne; pozostałe wyszarzone z „Sformatuj do NTFS…”), „Otwórz okno”, „Odinstaluj pomocnika”, „Zakończ”. Zamknięcie okna nie kończy programu.
- Okno: lista urządzeń po lewej; po prawej tabela Nazwa / Rozmiar / Zmieniono, przyciski wstecz, „+ Folder”, wysuń; upuszczanie plików z Findera na tabelę; przeciąganie wierszy do Findera (`NSFilePromiseProvider`, zgranie przez `TransferQueue.download`); Delete i menu kontekstowe: „Usuń”, „Zmień nazwę”, „Zapisz na Macu…”.
- Usuwanie: alert „Usunąć trwale N elementów? Tej operacji nie można cofnąć.”
- `FormatSheet`: nazwa, producent i rozmiar urządzenia, pole etykiety (domyślnie `PENDRIVE`), ostrzeżenie o utracie danych, przycisk „Sformatuj” aktywny dopiero po zaznaczeniu „Rozumiem, że wszystkie dane zostaną usunięte”.
- Pasek dolny: postęp, „Anuluj”, wolne miejsce; w trakcie zapisu napis „Nie wyjmuj nośnika”.
- `InstallView`, gdy `HelperState != .ready`: wyjaśnienie i przycisk „Zainstaluj pomocnika” (jedno hasło).
- `buildId`: skrót SHA-256 pliku `ntfshelperd`, wpisywany przez `make-app.sh` do `Info.plist` (`NTFSMBuildId`) i przekazywany pomocnikowi przez `--build-id` w pliku launchd.

- [ ] **Step 1:** Widoki i `make-app.sh` (`swift build -c release`, złożenie paczki, `codesign -s - --deep`).
- [ ] **Step 2:** Run `scripts/make-app.sh && open "build/NTFS Manager.app"` → ikona w pasku, okno z `InstallView`.
- [ ] **Step 3:** Zrzut ekranu okna i menu (`screencapture`) i sprawdzenie z szkicem.
- [ ] **Step 4:** `README.md`: budowa, instalacja, odinstalowanie, ograniczenia. Commit.

### Task 9: Próba na żywo

Wymaga użytkownika: instalacja pomocnika to hasło administratora, a format niszczy dane na nośniku.

- [ ] **Step 1:** Cały zestaw: `swift test` i `NTFSM_SLOW=1 swift test` → wszystko PASS.
- [ ] **Step 2:** Poprosić użytkownika o instalację pomocnika (hasło) i podłączenie nośnika, którego zawartość może przepaść.
- [ ] **Step 3:** Na prawdziwym nośniku: format → wgranie folderu z polskimi nazwami i pliku > 4 GB → usunięcie części → wysunięcie. Po ponownym włożeniu macOS podpina go własnym sterownikiem i sumy plików się zgadzają.
- [ ] **Step 4:** Sprawdzić, że pomocnik odmawia dla dysku wewnętrznego: żądanie `list` dla `disk0s1` → `notAllowed`.
- [ ] **Step 5:** Przekazać użytkownikowi listę do sprawdzenia w Windowsie: `chkdsk X:` bez błędów, otwarcie plików, zapis z Windows i ponowny odczyt w aplikacji.
