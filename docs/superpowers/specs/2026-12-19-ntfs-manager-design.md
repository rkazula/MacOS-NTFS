# NTFS Manager dla macOS — projekt

Data: 2026-12-19. Nazwa robocza „NTFS Manager” (decyzja wykonawcy, do zmiany).

## Po co

macOS 27 potrafi tylko czytać NTFS. Użytkownik chce na Macu formatować pendrive'y do NTFS,
wgrywać na nie pliki i usuwać z nich pliki tak, żeby nośnik działał potem bez zarzutu
w Windowsie i innych urządzeniach.

## Cele

1. Sformatować cały pendrive do NTFS.
2. Wgrywać pliki i foldery na pendrive NTFS.
3. Usuwać pliki i foldery z pendrive'a NTFS.
4. Aplikacja okienkowa plus ikona dysku w górnym pasku, która pokazuje, że program działa,
   i listę podłączonych urządzeń z NTFS.
5. Po jednorazowej instalacji żadna operacja nie pyta o hasło.
6. Nośnik po każdej operacji jest poprawnym NTFS: Windows otwiera go bez komunikatu o naprawie.

Dodane przez wykonawcę, bo bez nich program jest niewygodny (do odrzucenia przez użytkownika):
przeglądanie zawartości, tworzenie folderu, zmiana nazwy, zgrywanie plików z pendrive'a na Maca,
bezpieczne wysuwanie.

## Poza zakresem

- Zapisywalny pendrive w Finderze i innych programach (to był odrzucony wariant B).
- Edycja plików „w miejscu” na pendrive.
- Naprawa uszkodzonych woluminów, zmiana rozmiaru partycji, wiele partycji na jednym nośniku.
- Kompresja i szyfrowanie NTFS, uprawnienia ACL Windows (pliki dostają domyślne, dostępne dla wszystkich).
- Dystrybucja innym osobom (podpis Developer ID, notaryzacja, instalator). Program jest dla jednego Maca.

## Czego ma nigdy nie robić

- Dotknąć dysku wewnętrznego albo czegokolwiek, co nie jest zewnętrznym nośnikiem wymiennym.
  To sprawdza pomocnik działający jako root, niezależnie od tego, co przyśle okno programu.
- Sformatować nośnik bez wyraźnego potwierdzenia z nazwą i rozmiarem urządzenia.
- Zostawić wolumin w stanie niespójnym po zakończonej operacji.
- Zapisywać na wolumin, który Windows zostawił zahibernowany lub oznaczony jako „brudny”
  (wtedy tylko odczyt i jasny komunikat, co zrobić w Windowsie).

## Ograniczenia zastane

- Mac z Apple Silicon (arm64), macOS 27.2.1, Swift 6.4, tylko Command Line Tools (bez Xcode).
- Brak certyfikatu do podpisywania kodu: podpis ad-hoc.
- Urządzenia `/dev/disk*` należą do root:operator z prawami 640, więc zapis wymaga roota.
- Brak autoconf/automake: silnik budujemy z oficjalnej paczki wydania, która ma gotowy `configure`.
- ntfs-3g jest na licencji GPL-2.0-or-later, więc cały program też jest GPL.

## Rozważane podejścia

| | Opis | Za | Przeciw |
|---|---|---|---|
| **A (wybrane)** | Aplikacja z wbudowaną biblioteką libntfs-3g zapisuje wprost na urządzenie; pliki obsługuje się w oknie programu | Bez rozszerzeń systemowych, odporne na aktualizacje macOS, mało elementów | Pendrive nie jest zapisywalny w Finderze |
| B | ntfs-3g + macFUSE, pendrive jako zwykły dysk w Finderze | Zapis z każdego programu | Wymaga macFUSE i zgody w ustawieniach zabezpieczeń; najbardziej kruche na nowym macOS |
| C | Ukryta maszyna z Linuksem i jego sterownikiem | Sterownik jądra Linuksa | Ciężkie i wolne jak na trzy proste czynności |

Użytkownik wybrał A. Własna implementacja NTFS od zera odpadła od razu: format jest zamknięty,
a wymóg to pełna kompatybilność.

## Decyzje użytkownika

- Aplikacja okienkowa.
- Ikona dysku w górnym pasku z listą podłączonych urządzeń z obsługą NTFS.
- Silnik: znany silnik z Linuksa (ntfs-3g).
- Zapis bezpośrednio na urządzenie, bez hasła. Uzgodnione doprecyzowanie: hasło administratora
  pada dokładnie raz, przy instalacji pomocnika; macOS nie pozwala inaczej.

## Budowa (decyzje wykonawcy)

Trzy części:

**1. Silnik** — ntfs-3g z oficjalnej paczki wydania, zbudowany bez części FUSE
(`./configure --disable-ntfs-3g`), jako biblioteka statyczna libntfs-3g plus kod `mkntfs`.
Wersja przypięta, źródła pobierane skryptem i sprawdzane sumą kontrolną.

**2. Pomocnik (`ntfshelperd`)** — demon uruchamiany przez launchd jako root, linkowany z libntfs-3g.
Jedyny element, który dotyka urządzenia. Operacje:

- lista zawartości folderu,
- wgranie pliku/folderu (strumieniowo, z postępem, z możliwością anulowania),
- zgranie pliku/folderu na Maca (plik wynikowy tworzony jako użytkownik, nie jako root),
- usunięcie pliku/folderu (rekurencyjnie),
- utworzenie folderu, zmiana nazwy,
- formatowanie,
- informacje o woluminie (etykieta, rozmiar, wolne miejsce, stan „brudny”),
- wysunięcie.

Rozmowa z aplikacją: gniazdo Unix, komunikaty JSON w liniach. Pomocnik sprawdza tożsamość
drugiej strony (`getpeereid`) i przyjmuje polecenia tylko od użytkownika, który go zainstalował.
Każde polecenie wskazuje urządzenie, a pomocnik sam weryfikuje przez DiskArbitration/IOKit,
że to nośnik zewnętrzny i wymienny; inaczej odmawia.

Spójność: wolumin jest otwierany na czas serii operacji i zamykany (z pełnym zrzutem na nośnik)
zaraz po jej zakończeniu oraz po ok. 2 s bezczynności. Dzięki temu wyjęcie pendrive'a bez
wysuwania między operacjami nie psuje systemu plików. Przed otwarciem do zapisu pomocnik odpina
systemowe podpięcie tylko-do-odczytu, żeby macOS nie trzymał nieaktualnego obrazu.

**3. Aplikacja** — Swift + SwiftUI, budowana przez SwiftPM i składana w `.app` skryptem.
Interfejs po polsku.

- Ikona dysku w górnym pasku (`MenuBarExtra`): lista zewnętrznych nośników. NTFS z etykietą,
  rozmiarem i wolnym miejscem; pozostałe nośniki wymienne wyszarzone z akcją „Sformatuj do NTFS”.
  Kliknięcie otwiera okno na tym urządzeniu. Jest też „Zakończ”.
- Okno: po lewej urządzenia, po prawej zawartość bieżącego folderu.
- Wykrywanie podłączenia i odłączenia na żywo (DiskArbitration).
- Zamknięcie okna nie kończy programu; zostaje ikona w pasku.

```
┌──────────────────────────────────────────────────────────────┐
│ NTFS Manager                                                 │
├───────────────┬──────────────────────────────────────────────┤
│ URZĄDZENIA    │ ‹ ›  KINGSTON / Zdjęcia        [+ Folder] [⏏]│
│ ● KINGSTON    ├──────────────────────────────────────────────┤
│   32 GB NTFS  │ Nazwa               Rozmiar   Zmieniono      │
│ ○ SanDisk     │ 📁 Wakacje          —         12.12.2026     │
│   64 GB exFAT │ 📄 raport.pdf       2,1 MB    18.12.2026     │
│   [Sformatuj] │ 📄 film.mkv         6,4 GB    01.12.2026     │
│               │                                              │
│               │      przeciągnij tu pliki, aby je wgrać      │
├───────────────┴──────────────────────────────────────────────┤
│ Kopiowanie film.mkv  ████████░░░░ 64%  [Anuluj]   Wolne 9 GB │
└──────────────────────────────────────────────────────────────┘
```

Wgrywanie: przeciągnięcie z Findera albo przycisk wyboru plików. Zgrywanie: przeciągnięcie
z okna do Findera albo „Zapisz na Macu…”. Usuwanie: klawisz Delete lub menu kontekstowe,
z potwierdzeniem; usuwanie jest trwałe (bez kosza).

### Formatowanie

- Zawsze cały nośnik: nowa tablica partycji z jedną partycją NTFS. MBR dla nośników do 2 TB
  (najszersza zgodność z Windows, telewizorami, konsolami), GPT powyżej.
- Szybki format, klaster domyślny (4 KB), etykieta podawana przez użytkownika.
- Potwierdzenie pokazuje nazwę, producenta i rozmiar urządzenia oraz informację, że dane znikną.

### Zgodność z Windows

- Nazwy niedozwolone w Windows są odrzucane z komunikatem: znaki `\ / : * ? " < > |`, kropka
  lub spacja na końcu, nazwy zastrzeżone (CON, PRN, AUX, NUL, COM1–9, LPT1–9).
- Nazwy w Unicode (polskie znaki), długie nazwy, pliki powyżej 4 GB.
- Atrybuty rozszerzone i pliki `._*` / `.DS_Store` z Maca nie są przenoszone.
- Konflikt nazw przy wgrywaniu: pytanie „Zastąp / Pomiń / Zachowaj oba”.

### Instalacja

Przy pierwszym uruchomieniu aplikacja wyjaśnia, po co pomocnik, i prosi raz o hasło
administratora. Kopiuje pomocnika do `/Library/PrivilegedHelperTools` i jego opis do
`/Library/LaunchDaemons`. W menu jest „Odinstaluj pomocnika”. Po przebudowie programu
aplikacja wykrywa starszą wersję pomocnika i prosi o ponowną instalację.

## Jak sprawdzamy, że działa

- Testy automatyczne na obrazach dysków (plik podpięty jako urządzenie przez `hdiutil`),
  bez prawdziwego pendrive'a: format → wgranie → odczyt → usunięcie.
- Niezależna kontrola wyniku: macOS podpina wolumin swoim własnym sterownikiem tylko-do-odczytu
  i sumy kontrolne plików muszą się zgadzać; dodatkowo sprawdzenie spójności narzędziami ntfs-3g.
- Przypadki: polskie znaki, długie nazwy, plik > 4 GB, tysiące małych plików, pełny nośnik,
  anulowanie w połowie, wyjęcie obrazu między operacjami.
- Próba na prawdziwym pendrive: wymaga, żeby użytkownik podłączył nośnik, którego zawartość
  może przepaść.
- Ostateczny test w Windowsie (`chkdsk`, otwarcie plików) wykonuje użytkownik; z Maca nie da się
  go przeprowadzić.

## Ryzyka

- **Budowa libntfs-3g na macOS arm64 bez FUSE** nie została jeszcze sprawdzona. To pierwszy krok
  planu; jeśli się nie powiedzie, wracamy do rozmowy o podejściu.
- Pomocnik działa jako root: jego powierzchnia jest celowo mała (stała lista operacji, weryfikacja
  urządzenia i nadawcy po stronie pomocnika).
- Wyjęcie pendrive'a w trakcie zapisu może uszkodzić wgrywany plik; tego nie da się wykluczyć,
  da się tylko zawęzić okno i ostrzegać w interfejsie.

## Doprecyzowania po przeglądzie (decyzje wykonawcy)

1. **Formatowanie może być osobnym programem.** Jeśli kodu `mkntfs` nie da się wygodnie wbudować
   w pomocnika, pomocnik uruchamia dołączony do aplikacji binarny `mkntfs` z tej samej paczki
   ntfs-3g. To nadal ten sam silnik i nie wymaga powrotu do rozmowy o podejściu. Powrót jest
   potrzebny dopiero wtedy, gdy na macOS nie buduje się ani biblioteka, ani `mkntfs`.
2. **Tablica partycji:** pomocnik odpina wszystkie woluminy nośnika, wywołuje
   `diskutil partitionDisk` (MBR lub GPT, jedna partycja bez systemu plików), ustawia typ partycji
   na NTFS (0x07 w MBR, „Microsoft Basic Data” w GPT), po czym uruchamia `mkntfs` na nowej partycji.
   Własnego kodu zapisującego tablicę partycji nie piszemy.
3. **Które urządzenia są dozwolone:** każdy fizyczny nośnik zewnętrzny (USB, Thunderbolt, czytnik
   kart), także dysk zewnętrzny zgłaszający się jako „niewymienny”, bo wiele pendrive'ów tak robi.
   Nigdy: dysk wewnętrzny, dysk startowy, obraz dysku. Obrazy dysków są dopuszczone wyłącznie
   w trybie testowym pomocnika, włączanym przy budowie testów, nie w zainstalowanej wersji.
4. **Systemowe podpięcie tylko-do-odczytu:** gdy aplikacja zaczyna pracę z nośnikiem, pomocnik go
   odpina (zwykłe odpięcie, bez wymuszania). Jeśli jakiś program trzyma na nim otwarte pliki,
   aplikacja pokazuje komunikat i nie zapisuje. Nośnik pozostaje odpięty od Findera do wysunięcia;
   nie podpinamy go z powrotem automatycznie.
5. **Bezpieczeństwo rozmowy z pomocnikiem:** gniazdo w `/var/run`, właścicielem jest użytkownik,
   który instalował, prawa 600. Pomocnik nigdy nie otwiera ścieżek na Macu jako root: aplikacja
   sama otwiera pliki źródłowe i docelowe z prawami użytkownika i przekazuje pomocnikowi gotowe
   deskryptory przez gniazdo. Sprawdzanie podpisu kodu nadawcy pomijamy (podpis ad-hoc niczego nie
   dowodzi); dla programu na jednym Macu przyjmujemy, że procesy tego użytkownika są zaufane
   w zakresie nośników zewnętrznych.
6. **Wolumin po Windowsie:** stosujemy standardowe zachowanie ntfs-3g. Zwykłe „niepoprawne
   odłączenie” silnik obsługuje sam i pozwala zapisywać. Zapis blokujemy tylko przy hibernacji
   lub „szybkim uruchamianiu” Windows, z komunikatem, jak wyłączyć to w Windowsie. Narzędzia do
   naprawy (`ntfsfix`) nie udostępniamy. To zastępuje wcześniejszy zapis o woluminie „brudnym”.
7. **Pliki Maca:** `._*` i `.DS_Store` są pomijane tylko przy wgrywaniu. Pliki o takich nazwach,
   które już są na nośniku, widać na liście i można je usunąć.
8. **Położenie aplikacji** jest dowolne. Zgodność wersji pomocnika z aplikacją sprawdzamy po
   identyfikatorze budowy zwracanym przez pomocnika.

## Zostawione wykonawcy

Układ kodu i modułów, dokładny kształt komunikatów, wygląd szczegółów interfejsu, ikona,
rozmiar buforów, sposób raportowania postępu, uruchamianie przy logowaniu (domyślnie wyłączone).
