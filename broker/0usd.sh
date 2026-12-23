#!/usr/bin/env bash
# uszkodz_mp4.sh — odwracalnie uszkadza pliki MP4 i nadaje im generyczne nazwy
#
# Co robi z każdym plikiem *.mp4:
#   1. zmienia nazwę na file1, file2, ... (BEZ rozszerzenia, ten sam katalog),
#      a oryginalną nazwę zapisuje do names.txt (w katalogu tego skryptu);
#   2. zamazuje zerami pierwsze N bajtów (nagłówek ftyp) → plik nieodtwarzalny;
#   3. oryginalny nagłówek + oryginalny rozmiar chowa na KOŃCU pliku
#      (trailer ze znacznikiem) — dzięki temu brak osobnej kopii zapasowej.
#
# Naprawa: ./napraw_mp4.sh przywraca zawartość (bajt w bajt) i nazwy z names.txt.
#
# Użycie:
#   ./uszkodz_mp4.sh              # tryb auto: wszystkie *.mp4 w katalogu skryptu i podkatalogach
#   ./uszkodz_mp4.sh a.mp4 b.mp4  # tylko podane pliki (też zmienią nazwy)
#   HEADER_LEN=64 ./uszkodz_mp4.sh   # więcej zamazanych bajtów (przy naprawie też!)
#
# Uwaga: names.txt zakłada, że nazwy plików nie zawierają znaków nowej linii.

set -euo pipefail

MAGIC="MP4REV1!"       # znacznik na końcu uszkodzonego pliku
SIZE_LEN=20            # szerokość pola z rozmiarem (cyfry ASCII)
HEADER_LEN="${HEADER_LEN:-32}"   # ile bajtów nagłówka zamazać

usage() {
    echo "Użycie: $0 [plik.mp4 ...]" >&2
    echo "  bez argumentów : przetwarza wszystkie *.mp4 w katalogu skryptu i podkatalogach" >&2
    echo "  z argumentami  : przetwarza tylko podane pliki" >&2
    echo "Każdy plik dostaje generyczną nazwę fileN (bez rozszerzenia);" >&2
    echo "oryginalne nazwy trafiają do names.txt." >&2
    exit 1
}

case "${1:-}" in -h|--help) usage ;; esac

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
names_file="$script_dir/names.txt"

# ścieżka bezwzględna (z normalizacją "." i "..")
abs() {
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$1"
    else
        case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac
    fi
}

# mapa znanych wpisów z names.txt: ścieżka (względna lub absolutna) → oryginalna nazwa.
# Wczytujemy PRZED zbiorem plików, bo przemianowane pliki (fileN) nie mają
# już rozszerzenia .mp4 i find ich sam nie znajdzie.
declare -A known=()
if [ -f "$names_file" ]; then
    while IFS=$'\t' read -r np op; do
        [ -z "$np" ] && continue
        known["$np"]="${op:-?}"
    done < "$names_file"
fi

# --- zestaw plików do przetworzenia ---
auto=0
if [ $# -ge 1 ]; then
    files=()
    for a in "$@"; do files+=("$(abs "$a")"); done
else
    auto=1
    files=()
    # -print0 / read -d '' : nazwy ze spacjami, polskimi znakami itp.
    while IFS= read -r -d '' f; do
        files+=("$f")
    done < <(find "$script_dir" -type f -iname '*.mp4' -print0)
    # dorzuć pliki już przemianowane (fileN wskazane w names.txt)
    for np in "${!known[@]}"; do
        case "$np" in
            /*) t="$np" ;;
            *)  t="$script_dir/$np" ;;
        esac
        if [ -f "$t" ]; then files+=("$t"); fi
    done
    if [ "${#files[@]}" -eq 0 ]; then
        echo "Nie znaleziono plików .mp4 ani wpisów w names.txt w: $script_dir"
        exit 0
    fi
    echo "Tryb automatyczny: do przetworzenia ${#files[@]} plików w: $script_dir"
fi

magic_len=${#MAGIC}
trailer_len=$((HEADER_LEN + SIZE_LEN + magic_len))

# Pliki tymczasowe: znacznik porównujemy przez cmp (bez $(...) na danych
# binarnych — bash wycina wtedy bajty 0x00 i wypisuje ostrzeżenie).
tmp=""
magic_file=""
trap '[ -n "$tmp" ] && rm -f "$tmp"; [ -n "$magic_file" ] && rm -f "$magic_file"' EXIT
tmp=$(mktemp)
magic_file=$(mktemp)
printf '%s' "$MAGIC" > "$magic_file"

n_ok=0; n_ren=0; n_skip=0; n_err=0
counter=1                      # numeracja file1, file2, ...

for f in "${files[@]}"; do
    if [ ! -f "$f" ]; then
        echo "POMINIĘTY (nie istnieje): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    orig_path="$f"
    size=$(( $(wc -c < "$f") ))          # rozmiar oryginalny

    # ścieżka względna katalogu skryptu (klucz w names.txt)
    case "$f" in
        "$script_dir"/*) rel="${f#"$script_dir"/}" ;;
        *) rel="$f" ;;
    esac

    # czy plik jest już uszkodzony? (znacznik na końcu)
    already=0
    if [ "$size" -ge "$magic_len" ]; then
        if ! tail -c "$magic_len" "$f" > "$tmp" 2>/dev/null; then
            echo "POMINIĘTY (brak prawa odczytu): $f" >&2
            n_err=$((n_err+1)); continue
        fi
        if cmp -s "$tmp" "$magic_file"; then already=1; fi
    fi

    # już uszkodzony i już wpisany do names.txt → nic do zrobienia
    if [ "$already" -eq 1 ] && [ -n "${known[$rel]+x}" ]; then
        [ "$auto" -eq 1 ] || echo "Już uszkodzony i zrenomowany, pomijam: $f"
        n_skip=$((n_skip+1)); continue
    fi

    # Plik musi zmieścić nagłówek + nasz trailer
    if [ "$size" -lt $((trailer_len + HEADER_LEN)) ]; then
        echo "POMINIĘTY (za mały): $f" >&2
        n_err=$((n_err+1)); continue
    fi

    # Zapisz oryginalne bajty nagłówka (+ rozmiar + znacznik = kompletny trailer)
    if ! dd if="$f" of="$tmp" bs=1 count="$HEADER_LEN" status=none 2>/dev/null; then
        echo "POMINIĘTY (błąd odczytu nagłówka): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    if [ "$(wc -c < "$tmp")" -ne "$HEADER_LEN" ]; then
        echo "POMINIĘTY (za mały nagłówek): $f" >&2
        n_err=$((n_err+1)); continue
    fi
    printf '%020d' "$size" >> "$tmp"
    printf '%s' "$MAGIC"   >> "$tmp"     # tmp = kompletny trailer (60 bajtów)

    # --- zmiana nazwy na generyczną (jeszcze nie wpisany w names.txt) ---
    renamed=0
    if [ -z "${known[$rel]+x}" ] && ! [[ "${f##*/}" =~ ^file[0-9]+$ ]]; then
        dir="${f%/*}"
        # unikaj kolizji z istniejącymi plikami (np. użytkownik ma już plik file1)
        while [ -e "$dir/file$counter" ] && [ "$dir/file$counter" != "$f" ]; do
            counter=$((counter+1))
        done
        target="$dir/file$counter"
        counter=$((counter+1))
        if [ "$target" != "$f" ]; then
            # klucz wpisu = NOWA (generyczna) ścieżka, wartość = oryginalna nazwa
            case "$target" in
                "$script_dir"/*) new_rel="${target#"$script_dir"/}" ;;
                *) new_rel="$target" ;;
            esac
            # najpierw zapisz wpis, potem mv; przy błędzie mv cofamy wpis
            printf '%s\t%s\n' "$new_rel" "${f##*/}" >> "$names_file"
            if mv -- "$f" "$target"; then
                f="$target"
                rel="$new_rel"
                known["$rel"]="${orig_path##*/}"
                renamed=1
            else
                sed -i '$d' "$names_file" 2>/dev/null || true
                echo "BŁĄD: nie udało się zmienić nazwy: $orig_path" >&2
                n_err=$((n_err+1)); continue
            fi
        fi
    fi

    # Plik był już uszkodzony (tylko brakowało zmiany nazwy) — kończymy tutaj
    if [ "$already" -eq 1 ]; then
        if [ "$renamed" -eq 1 ]; then
            echo "RENOMOWANO (plik był już uszkodzony): $orig_path → $f  (nazwa w names.txt)"
            n_ren=$((n_ren+1))
        else
            n_skip=$((n_skip+1))
        fi
        continue
    fi

    # --- psucie zawartości ---
    # trailer (oryginalny nagłówek + rozmiar + znacznik) dopisywany jednym zapisem
    cat "$tmp" >> "$f"
    # zamazujemy nagłówek zerami — plik staje się nieodtwarzalny
    dd if=/dev/zero of="$f" bs=1 count="$HEADER_LEN" conv=notrunc status=none

    new_size=$(( $(wc -c < "$f") ))
    if [ "$renamed" -eq 1 ]; then
        echo "USZKODZONO: $orig_path → $f  (nagłówek $HEADER_LEN B zamazany, $size → $new_size, nazwa w names.txt)"
        n_ren=$((n_ren+1))
    else
        echo "USZKODZONO: $f  (nagłówek $HEADER_LEN bajtów zamazany, rozmiar $size → $new_size)"
    fi
    n_ok=$((n_ok+1))
done

echo "Gotowe: uszkodzono $n_ok, zrenomowano $n_ren, pominięto $n_skip, błędy $n_err"

