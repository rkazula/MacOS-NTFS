<p align="center"><img src="docs/icon.png" width="160" alt="Ikona NTFS Manager"></p>

# NTFS Manager

Program dla macOS do pracy z nośnikami NTFS: formatuje pendrive'y i dyski zewnętrzne do NTFS,
wgrywa na nie pliki, zgrywa je na Maca, usuwa, zmienia nazwy i tworzy foldery. Okno programu plus
ikona dysku w górnym pasku z listą podłączonych urządzeń.

Zapis wykonuje silnik [ntfs-3g](https://github.com/tuxera/ntfs-3g) (ten sam, którego używa Linux),
wbudowany w program. Nie wymaga macFUSE ani rozszerzeń systemowych.

## Budowa

Wymagania: macOS 14+, Command Line Tools (`xcode-select --install`). Xcode nie jest potrzebny.

```
scripts/make-app.sh        # pobiera i buduje ntfs-3g, buduje program → build/NTFS Manager.app
scripts/test.sh            # testy (na obrazach dysków, bez prawdziwego nośnika)
NTFSM_SLOW=1 scripts/test.sh --filter largeFile    # test pliku 4,5 GB
scripts/dev-demo.sh        # uruchamia program na próbnym obrazie dysku, bez hasła
scripts/make-icns.sh       # rysuje ikonę od nowa (scripts/make-icon.swift) → Resources/AppIcon.icns
```

## Instalacja i pierwsze uruchomienie

1. Skopiuj `build/NTFS Manager.app` do `Programy` (albo uruchom z miejsca).
2. Przy pierwszym uruchomieniu kliknij „Zainstaluj pomocnika” i podaj hasło administratora — jeden raz.
   Pomocnik to mały program systemowy, jedyny element z dostępem do urządzeń. Potem formatowanie,
   kopiowanie i usuwanie działają bez pytania o hasło.
3. Po przebudowaniu programu pojawi się „Zaktualizuj pomocnika” (ponownie jedno hasło).

Odinstalowanie pomocnika: ikona w górnym pasku → „Odinstaluj pomocnika…”.

## Jak to działa

- `ntfshelperd` (root, uruchamiany przez launchd) słucha na `/var/run/ntfsmanager.sock` i przyjmuje
  polecenia tylko od użytkownika, który go zainstalował.
- Pomocnik dotyka wyłącznie fizycznych nośników zewnętrznych. Dysk wewnętrzny, dysk startowy i obrazy
  dysków są odrzucane przy każdym poleceniu.
- Pliki na Macu otwiera sama aplikacja i przekazuje pomocnikowi gotowe deskryptory; pomocnik nie
  otwiera żadnych ścieżek na Macu.
- Na czas pracy nośnik jest odpinany od Findera. Wolumin jest zamykany (z pełnym zapisem na nośnik)
  po każdej serii operacji i po 2 sekundach bezczynności.

## Ograniczenia

- Pliki obsługuje się w oknie programu; nośnik nie jest zapisywalny w Finderze.
- Nośnik zostawiony przez Windows w hibernacji lub z „szybkim uruchamianiem” jest tylko do odczytu
  po stronie Windows — program odmówi zapisu i powie, co zrobić.
- Nośnik wyjęty z Windowsa bez „Bezpiecznego usuwania” ma niezamknięty dziennik. Program nie zmienia
  go po cichu: pokazuje komunikat i przycisk „Napraw i otwórz” (niedokończone przez Windows zmiany
  zostaną odrzucone). Bezpieczniej jest podłączyć nośnik do Windowsa i wysunąć go poprawnie.
- Gdy program pracuje na nośniku, macOS nie może go w tym czasie podpiąć (np. z Narzędzia dyskowego).
- Nazwy, których nie przyjmuje Windows (`\ / : * ? " < > |`, kropka lub spacja na końcu, CON, NUL,
  COM1… itd.), są odrzucane. Pliki `.DS_Store` i `._*` nie są wgrywane.
- Zmiana samej wielkości liter w nazwie (`a.txt` → `A.txt`) nie jest obsługiwana.
- „Zastąp” wymaga miejsca na stary i nowy plik jednocześnie (stary znika dopiero, gdy nowy jest cały). Folderu nie da się zastąpić plikiem.
- Daty modyfikacji plików są zachowywane przy kopiowaniu w obie strony.
- Usuwanie jest trwałe (bez kosza). Bez naprawy uszkodzonych woluminów, kompresji, szyfrowania i ACL.
- Program jest podpisany ad-hoc i przeznaczony do użytku na tym Macu.

## Stan projektu

Program przechodzi testy automatyczne na obrazach dysków (zapis weryfikowany niezależnie przez
sterownik NTFS macOS) i został sprawdzony przez autora na prawdziwym pendrive. Mimo to, zanim użyjesz
go na nośniku z ważnymi danymi, zrób kopię zapasową — to młody projekt.

## Licencja

GPL-2.0-or-later (wymóg licencji ntfs-3g). Pełny tekst w pliku `LICENSE`.
