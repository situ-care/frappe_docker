#!/usr/bin/env bash
# Crea una copia del entorno de Python del bench en el disco propio del contenedor. Es opcional.
#
# Para qué: cuando el repositorio está en un montaje lento (por ejemplo, el disco de Windows visto
# desde Docker Desktop), cada proceso de Python paga miles de lecturas de archivos pequeños al
# importar librerías. La copia deja en el disco del contenedor lo que casi no cambia (las librerías y
# las apps de APPS_NATIVAS). La app que se está desarrollando sigue en el bench: un cambio o un test
# nuevo se ve al instante, sin copiar nada.
#
# No toca `env/`: crea un entorno aparte. Se usa llamando a su Python en vez de `env/bin/python`.
#
# Uso, desde la carpeta del bench y dentro del contenedor:
#   bash ../entorno_nativo.sh            # crea la copia si no existe
#   bash ../entorno_nativo.sh --estado   # dice si la copia quedó atrasada
#   bash ../entorno_nativo.sh --rehacer  # la crea de nuevo (la anterior sirve hasta que termine)
#
# Variables opcionales:
#   ENTORNO_NATIVO  carpeta de destino, con ruta absoluta (por defecto ~/env-nativo)
#   APPS_NATIVAS    apps que se copian (por defecto "frappe erpnext healthcare hrms")
#
# Hay que rehacerla cuando cambian las dependencias o el commit de una app copiada (`--estado` lo
# avisa; no detecta cambios sin commit). La copia se pierde si se recrea el contenedor.

set -euo pipefail

BENCH="$(pwd)"
DEST="${ENTORNO_NATIVO:-$HOME/env-nativo}"
TMP="$DEST.copiando"
MARCA="$DEST/.copia-nativa"
read -r -a APPS <<<"${APPS_NATIVAS:-frappe erpnext healthcare hrms}"

fallar() {
	echo "$1" >&2
	exit 1
}

case "${1:-}" in
"" | --estado | --rehacer) ;;
*) fallar "Opción desconocida: $1. Opciones: --estado, --rehacer." ;;
esac

[ -f "$BENCH/sites/apps.txt" ] && [ -d "$BENCH/env" ] ||
	fallar "Corre esto desde la carpeta del bench (la que tiene sites/apps.txt y env/)."
[[ $DEST == /* ]] || fallar "ENTORNO_NATIVO debe ser una ruta absoluta."

# Solo se reemplaza o borra una carpeta que haya creado este script.
if [ -e "$DEST" ] && [ ! -f "$MARCA" ]; then
	fallar "$DEST ya existe y no la creó este script: elige otra con ENTORNO_NATIVO."
fi

presentes=()
for app in "${APPS[@]}"; do
	if [ -d "$BENCH/apps/$app" ]; then
		presentes+=("$app")
	fi
done

# Huella de lo que se copia: commit de cada app y lista de paquetes instalados.
huella() {
	local app
	for app in "${presentes[@]}"; do
		echo "$app $(git -C "$BENCH/apps/$app" rev-parse HEAD 2>/dev/null || echo sin-git)"
	done
	printf '%s\n' "$BENCH"/env/lib/python*/site-packages/*.dist-info | sed 's#.*/##' | sort
}

if [ "${1:-}" = "--estado" ]; then
	[ -f "$MARCA" ] || fallar "No hay copia en $DEST. Para crearla: bash $0"
	if [ "$(huella)" = "$(cat "$MARCA")" ]; then
		echo "La copia en $DEST está al día."
		exit 0
	fi
	echo "La copia en $DEST quedó atrasada (cambió una app o una dependencia). Para rehacerla: bash $0 --rehacer"
	exit 2
fi

if [ -f "$MARCA" ] && [ "${1:-}" != "--rehacer" ]; then
	echo "Ya existe la copia en $DEST. Para ver si está al día: bash $0 --estado"
	exit 0
fi

# $TMP puede quedar de una corrida interrumpida; solo se borra si la dejó este script.
if [ -e "$TMP" ] && [ ! -f "$TMP/.copia-en-curso" ]; then
	fallar "$TMP ya existe y no la creó este script: bórrala o elige otro destino."
fi
rm -rf "$TMP"
mkdir -p "$TMP/apps"
touch "$TMP/.copia-en-curso"
inicio=$(date +%s)
huella >"$TMP/.huella"

# Copia con tar de $1 a $2 las rutas (y exclusiones) restantes. tar sale con 1 si un archivo cambia
# mientras se lee, cosa que en un montaje lento pasa solo con las fechas: eso no es un error.
copiar() {
	local origen="$1" destino="$2"
	shift 2
	(cd "$origen" && { tar cf - --warning=no-file-changed "$@" || [ $? -eq 1 ]; }) | tar xf - -C "$destino"
}

echo "Copiando las librerías (env/)..."
copiar "$BENCH" "$TMP" env
if [ ${#presentes[@]} -gt 0 ]; then
	echo "Copiando ${presentes[*]}..."
	copiar "$BENCH/apps" "$TMP/apps" --exclude=node_modules --exclude=.git "${presentes[@]}"
fi

# Cada app instalada en modo editable tiene un archivo .pth con la ruta de su carpeta: las copiadas
# pasan a apuntar a la copia (con la ruta final) y las demás siguen apuntando al bench.
site_packages=("$TMP"/env/lib/python*/site-packages)
for app in "${presentes[@]}"; do
	pth="${site_packages[0]}/$app.pth"
	if [ -f "$pth" ]; then
		printf '%s' "$DEST/apps/$app" >"$pth"
	else
		echo "Aviso: no encontré $app.pth; $app se seguirá leyendo desde el bench." >&2
	fi
done

mv "$TMP/.huella" "$TMP/.copia-nativa"
rm "$TMP/.copia-en-curso"
rm -rf "$DEST"
mv "$TMP" "$DEST"

echo "Listo en $(($(date +%s) - inicio)) s: $DEST"
echo "Úsalo en vez de env/bin/python, por ejemplo:"
echo "  $DEST/env/bin/python apps/<app>/<script>.py"
