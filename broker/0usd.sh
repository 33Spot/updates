#!/usr/bin/env bash
# uszkodz_mp4.sh — odwracalnie uszkadza pliki MP4 i nadaje im generyczne nazwy
#
# Co robi z każdym plikiem *.mp4:
#   1. zmienia nazwę na file1, file2, ... (BEZ rozszerzenia, ten sam katalog);
#   2. zamazuje zerami pierwsze N bajtów (nagłówek ftyp) → plik nieodtwarzalny;
#   3. oryginalny nagłówek + oryginalny rozmiar chowa na KOŃCU pliku (trailer
#      ze znacznikiem) — dzięki temu nie trzeba osobnej kopii zapasowej.
#
# MAPA NAZW: oryginalne nazwy trafiają do ukrytego pliku .maptmp, a na koniec
# uruchomienia cała mapa jest kodowana w base64 i zapisywana jako OSTATNI plik
# fileN w katalogu skryptu — N to numer po ostatnim przetworzonym pliku
# (np. ostatni plik to file20 → mapa to file21). Dla postronnego wygląda to
# jak zwykły plik z danymi kolejnego numeru w sekwencji.
#
# Naprawa: ./napraw_mp4.sh znajduje plik(i) mapy po base64+znaczniku,
# dekoduje je, przywraca zawartość (bajt w bajt) i nazwy, kasuje mapę.
#
# Użycie:
#   ./uszkodz_mp4.sh              # tryb auto: wszystkie *.mp4 w katalogu skryptu i podkatalogach
#   ./uszkodz_mp4.sh a.mp4 b.mp4  # tylko podane pliki (też zmienią nazwy)
#   HEADER_LEN=64 ./uszkodz_mp4.sh   # więcej zamazanych bajtów (przy naprawie też!)
#
# Uwaga: nazwy plików w mapie nie mogą zawierać znaków nowej linii.

set -euo pipefail

MAGIC="MP4REV1!"       # znacznik na końcu uszkodzonego pliku (trailer)
SIZE_LEN=20            # szerokość pola z rozmiarem (cyfry ASCII)
HEADER_LEN="${HEADER_LEN:-32}"   # ile bajtów nagłówka zamazać
MAP_MARKER="#MP4MAP1"  # pierwsza linia mapy (WERSJA plain, przed kodowaniem w base64)

usage() {
    echo "Użycie: $0 [plik.mp4 ...]" >&2
    echo "  bez argumentów : przetwarza wszystkie *.mp4 w katalogu skryptu i podkatalogach" >&2
    echo "  z argumentami  : przetwarza tylko podane pliki" >&2
    echo "Każdy plik dostaje generyczną nazwę fileN (bez rozszerzenia);" >&2
    echo "oryginalne nazwy trafiają do pliku mapy fileN (base64) w katalogu skryptu." >&2
    exit 1
}

case "${1:-}" in -h|--help) usage ;; esac

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
names_file="$script_dir/names.txt"      # stary format (kompatybilność wstecz)
MAP_STAGING="$script_dir/.maptmp"       # skrytka na wpisy w trakcie pracy

# ścieżka bezwzględna (z normalizacją "." i "..")
abs() {
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$1"
    else
        case "$1" in /*) printf '%s\n' "$1" ;; *) printf '%s/%s\n' "$PWD" "$1" ;; esac
    fi
}

# Czy plik to mapa w formacie base64? (dekoduje się i zaczyna od znacznika)
# Test na zmiennych, nie na $(...) z danych binarnych — brak ostrzeżeń o NUL.
is_b64_map() {
    local d first
    [ -f "$1" ] || return 1
    d=$(base64 -d -- "$1" 2>/dev/null) || return 1
    first=${d%%$'\n'*}
    [ "$first" = "$MAP_MARKER" ]
}

# --- odkryj pliki mapy w katalogu skryptu (kolejność: stary names.txt,
#     fileN rosnąco, na końcu .maptmp) ---
map_files=()
if [ -f "$names_file" ]; then
    map_files+=("$names_file")
fi
fileN_buf=()
for p in "$script_dir"/file*; do
    [ -f "$p" ] || continue
    b="${p##*/}"
    [[ "$b" =~ ^file[0-9]+$ ]] || continue
    if is_b64_map "$p"; then fileN_buf+=("$p"); fi
done
if [ "${#fileN_buf[@]}" -gt 0 ]; then
    while IFS= read -r p; do map_files+=("$p"); done < <(
        for p in "${fileN_buf[@]}"; do
            b="${p##*/}"
            printf '%s\t%s\n' "${b#file}" "$p"
        done | sort -n | cut -f2 -
    )
fi
if [ -f "$MAP_STAGING" ]; then
    map_files+=("$MAP_STAGING")
fi

# --- wczytaj wpisy wszystkich map do tablicy known (klucz = ścieżka po zmianie) ---
declare -A known=()
for mf in "${map_files[@]}"; do
    [ -f "$mf" ] || continue
    while IFS=$'\t' read -r np op; do
        [ -z "$np" ] && continue
        [ "$np" = "$MAP_MARKER" ] && continue
        known["$np"]="${op:-?}"
    done < <(
        case "$mf" in
            "$names_file"|"${MAP_STAGING}") cat -- "$mf" ;;
            *) base64 -d -- "$mf" 2>/dev/null || true ;;
        esac
    )
done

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
    # dorzuć pliki już przemianowane (fileN wskazane w mapie) — find ich nie widzi
    for np in "${!known[@]}"; do
        case "$np" in
            /*) t="$np" ;;
            *)  t="$script_dir/$np" ;;
        esac
        if [ -f "$t" ]; then files+=("$t"); fi
    done
    if [ "${#files[@]}" -eq 0 ]; then
        echo "Nie znaleziono plików .mp4 ani wpisów w mapie w: $script_dir"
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

    # ścieżka względna katalogu skryptu (klucz w mapie)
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

    # już uszkodzony i już wpisany do mapy → nic do zrobienia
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

    # --- zmiana nazwy na generyczną (jeszcze nie wpisany do mapy) ---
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
            # najpierw wpis do skrytki (przed mv — bezpieczeństwo przy awarii),
            # potem mv; przy błędzie mv cofamy wpis
            if [ ! -f "$MAP_STAGING" ]; then
                printf '%s\n' "$MAP_MARKER" > "$MAP_STAGING"
            fi
            printf '%s\t%s\n' "$new_rel" "${f##*/}" >> "$MAP_STAGING"
            if mv -- "$f" "$target"; then
                f="$target"
                rel="$new_rel"
                known["$rel"]="${orig_path##*/}"
                renamed=1
            else
                sed -i '$d' "$MAP_STAGING" 2>/dev/null || true
                echo "BŁĄD: nie udało się zmienić nazwy: $orig_path" >&2
                n_err=$((n_err+1)); continue
            fi
        fi
    fi

    # Plik był już uszkodzony (tylko brakowało zmiany nazwy) — kończymy tutaj
    if [ "$already" -eq 1 ]; then
        if [ "$renamed" -eq 1 ]; then
            echo "RENOMOWANO (plik był już uszkodzony): $orig_path → $f  (nazwa w mapie)"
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
        echo "USZKODZONO: $orig_path → $f  (nagłówek $HEADER_LEN B zamazany, $size → $new_size, nazwa w mapie)"
        n_ren=$((n_ren+1))
    else
        echo "USZKODZONO: $f  (nagłówek $HEADER_LEN bajtów zamazany, rozmiar $size → $new_size)"
    fi
    n_ok=$((n_ok+1))
done

# ===== finalizacja mapy: .maptmp → base64 → OSTATNI plik fileN =====
map_out=""
if [ -f "$MAP_STAGING" ]; then
    if [ "$(wc -l < "$MAP_STAGING")" -gt 1 ]; then    # marker + chociaż jeden wpis
        # numer po ostatnim przetworzonym pliku (z omijaniem kolizji)
        while [ -e "$script_dir/file$counter" ]; do
            counter=$((counter+1))
        done
        map_out="$script_dir/file$counter"
        base64 -- "$MAP_STAGING" > "$map_out"
        rm -f "$MAP_STAGING"
    else
        rm -f "$MAP_STAGING"                          # tylko marker, brak wpisów
    fi
fi

echo "Gotowe: uszkodzono $n_ok, zrenomowano $n_ren, pominięto $n_skip, błędy $n_err"
if [ -n "$map_out" ]; then
    echo "Plik mapy (base64): $map_out"
fi

