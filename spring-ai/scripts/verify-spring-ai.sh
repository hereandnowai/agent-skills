#!/usr/bin/env bash
# verify-spring-ai.sh - check Spring AI APIs and property keys against the jars your project really uses.
#
# Reads only the local Maven repository (no network) unless you run the `resolve` command.
#
# Usage:
#   verify-spring-ai.sh [-p <project-dir>] [-v <spring-ai-version>] <command> [args]
#
# Commands:
#   version                 Print the Spring AI version resolved for the project.
#   artifacts [filter]      List artifactIds in spring-ai-bom for that version (optional grep filter).
#   props <prefix>          Print configuration property keys (name, type, default) starting with <prefix>,
#                           read from META-INF/spring-configuration-metadata.json in the autoconfigure jars.
#   class <fqcn>            Print the public API (javap) of a class. Inner classes use '$', quote them:
#                           'org.springframework.ai.chat.client.ChatClient$Builder'.
#                           Searches Spring AI jars first, then com/google, org/springframework, org/testcontainers.
#   find <SimpleName>       List jars (of that version) containing a class with this simple name.
#   resource <path-glob>    List non-class resources (e.g. 'schema-postgresql.sql') in Spring AI jars.
#   cat <jar-entry>         Print a resource from the Spring AI jars, e.g.
#                           org/springframework/ai/chat/memory/repository/jdbc/schema-postgresql.sql
#   resolve                 Run 'mvn -q -B dependency:resolve' in the project dir (uses the network).
#
# Environment:
#   MAVEN_REPO   Maven repository root (default: ~/.m2/repository)
#
# Examples:
#   verify-spring-ai.sh props spring.ai.google.genai.chat
#   verify-spring-ai.sh class 'org.springframework.ai.rag.retrieval.search.VectorStoreDocumentRetriever$Builder'
#   verify-spring-ai.sh find RetrievalAugmentationAdvisor
#   verify-spring-ai.sh artifacts vector-store

set -euo pipefail

PROJECT_DIR="."
VERSION_OVERRIDE=""
M2="${MAVEN_REPO:-$HOME/.m2/repository}"
AI_DIR="$M2/org/springframework/ai"

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }
die() { printf 'verify-spring-ai: %s\n' "$*" >&2; exit 1; }

while getopts ":p:v:h" opt; do
  case "$opt" in
    p) PROJECT_DIR="$OPTARG" ;;
    v) VERSION_OVERRIDE="$OPTARG" ;;
    h) usage 0 ;;
    *) usage 1 ;;
  esac
done
shift $((OPTIND - 1))
[[ $# -ge 1 ]] || usage 1
CMD="$1"; shift

command -v unzip >/dev/null 2>&1 || die "'unzip' is required."

# ---------------------------------------------------------------- version resolution
resolve_version() {
  if [[ -n "$VERSION_OVERRIDE" ]]; then echo "$VERSION_OVERRIDE"; return; fi
  local pom="$PROJECT_DIR/pom.xml" v=""
  if [[ ! -f "$pom" && -f "$PROJECT_DIR/backend/pom.xml" ]]; then pom="$PROJECT_DIR/backend/pom.xml"; fi
  if [[ -f "$pom" ]]; then
    # 1) <spring-ai.version>x</spring-ai.version>
    v="$(grep -o '<spring-ai.version>[^<]*</spring-ai.version>' "$pom" | head -1 | sed 's/<[^>]*>//g' || true)"
    # 2) version right after the spring-ai-bom artifactId
    if [[ -z "$v" ]]; then
      v="$(awk '/<artifactId>spring-ai-bom<\/artifactId>/{f=1} f && /<version>/{gsub(/.*<version>|<\/version>.*/,""); print; exit}' "$pom" || true)"
    fi
  fi
  if [[ -z "$v" ]]; then
    for g in "$PROJECT_DIR/build.gradle" "$PROJECT_DIR/build.gradle.kts" "$PROJECT_DIR/gradle.properties"; do
      [[ -f "$g" ]] || continue
      v="$(grep -oE "spring-ai-bom:[0-9][^\"')]*|springAiVersion[[:space:]]*=[[:space:]]*['\"]?[0-9][^'\" ]*" "$g" | head -1 | sed -E "s/.*[:=][[:space:]]*['\"]?//" || true)"
      [[ -n "$v" ]] && break
    done
  fi
  if [[ "$v" == \$\{* ]]; then die "version is a property reference ($v); pass -v <version>."; fi
  [[ -n "$v" ]] || die "could not find the Spring AI version in $PROJECT_DIR (pom.xml/build.gradle). Pass -v <version>."
  echo "$v"
}

VERSION="$(resolve_version)"

ai_jars() {
  [[ -d "$AI_DIR" ]] || die "no Spring AI artifacts in $AI_DIR. Run: $0 -p $PROJECT_DIR resolve"
  find "$AI_DIR" -path "*/$VERSION/*" -name '*.jar' ! -name '*-sources.jar' ! -name '*-javadoc.jar' 2>/dev/null | sort
}

require_jars() {
  local n; n="$(ai_jars | wc -l | tr -d ' ')"
  [[ "$n" -gt 0 ]] || die "no Spring AI $VERSION jars in $AI_DIR. Run: $0 -p $PROJECT_DIR resolve (needs network)."
}

json_props() {
  # stdin: metadata JSON; $1: prefix. Prints "name<TAB>type<TAB>default".
  local prefix="$1"
  if command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
prefix = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for p in data.get("properties", []):
    name = p.get("name", "")
    if name.startswith(prefix):
        typ = p.get("type", "")
        default = p.get("defaultValue", "")
        print(name + "\t" + str(typ) + "\t" + str(default))
' "$prefix"
  elif command -v jq >/dev/null 2>&1; then
    jq -r --arg p "$prefix" '.properties[]? | select(.name | startswith($p)) | "\(.name)\t\(.type // "")\t\(.defaultValue // "")"' 2>/dev/null || true
  else
    grep -o '"name": *"[^"]*"' | sed 's/.*"name": *"//; s/"$//' | grep "^$prefix" || true
  fi
}

# ---------------------------------------------------------------- commands
case "$CMD" in
  version)
    echo "$VERSION"
    ;;

  artifacts)
    filter="${1:-}"
    bom="$(find "$AI_DIR/spring-ai-bom/$VERSION" -name '*.pom' 2>/dev/null | head -1 || true)"
    [[ -n "$bom" ]] || die "spring-ai-bom $VERSION not in $M2. Run: $0 resolve"
    grep -o '<artifactId>[^<]*</artifactId>' "$bom" | sed 's/<[^>]*>//g' | sort -u | { if [[ -n "$filter" ]]; then grep -- "$filter" || true; else cat; fi; }
    ;;

  props)
    prefix="${1:-spring.ai}"
    require_jars
    found=0
    while IFS= read -r jar; do
      [[ "$jar" == *autoconfigure* || "$jar" == *spring-boot* ]] || continue
      if unzip -l "$jar" META-INF/spring-configuration-metadata.json >/dev/null 2>&1; then
        out="$(unzip -p "$jar" META-INF/spring-configuration-metadata.json | json_props "$prefix")"
        if [[ -n "$out" ]]; then
          found=1
          printf '# %s\n%s\n' "$(basename "$jar")" "$out"
        fi
      fi
    done < <(ai_jars)
    [[ "$found" -eq 1 ]] || echo "No properties with prefix '$prefix' in Spring AI $VERSION autoconfigure jars found locally. Is the starter in the pom, and resolved?"
    ;;

  class)
    fqcn="${1:-}"; [[ -n "$fqcn" ]] || die "usage: class <fully.qualified.Name>"
    command -v javap >/dev/null 2>&1 || die "'javap' (JDK) is required."
    entry="$(echo "$fqcn" | tr '.' '/').class"
    hit=""
    while IFS= read -r jar; do
      if unzip -l "$jar" "$entry" >/dev/null 2>&1; then hit="$jar"; break; fi
    done < <(ai_jars)
    if [[ -z "$hit" ]]; then
      for root in "$M2/com/google" "$M2/org/springframework" "$M2/org/testcontainers" "$M2/io/micrometer"; do
        [[ -d "$root" ]] || continue
        while IFS= read -r jar; do
          if unzip -l "$jar" "$entry" >/dev/null 2>&1; then hit="$jar"; break 2; fi
        done < <(find "$root" -name '*.jar' ! -name '*-sources.jar' ! -name '*-javadoc.jar' 2>/dev/null | sort -r)
      done
    fi
    [[ -n "$hit" ]] || die "class $fqcn not found in local jars (Spring AI $VERSION). Check the name with: $0 find <SimpleName>"
    echo "# $(basename "$hit")"
    cp="$(ai_jars | paste -sd: -)"
    javap -cp "$hit:$cp" "$fqcn" | grep -v -E '^\s+(private|protected)' | sed -E 's/java\.lang\.//g; s/java\.util\.//g'
    ;;

  find)
    name="${1:-}"; [[ -n "$name" ]] || die "usage: find <SimpleName>"
    require_jars
    while IFS= read -r jar; do
      unzip -l "$jar" 2>/dev/null | awk '{print $4}' | grep -E "(^|/)${name}(\\\$[A-Za-z0-9_]+)?\.class$" | grep -v '\$[0-9]' \
        | sed "s#^#$(basename "$jar"): #; s#/#.#g; s#\.class\$##" || true
    done < <(ai_jars)
    ;;

  resource)
    glob="${1:-}"; [[ -n "$glob" ]] || die "usage: resource <name-or-pattern>"
    require_jars
    while IFS= read -r jar; do
      unzip -l "$jar" 2>/dev/null | awk '{print $4}' | grep -v '\.class$' | grep -v '/$' | grep -- "$glob" \
        | sed "s#^#$(basename "$jar"): #" || true
    done < <(ai_jars)
    ;;

  cat)
    entry="${1:-}"; [[ -n "$entry" ]] || die "usage: cat <jar-entry-path>"
    require_jars
    while IFS= read -r jar; do
      if unzip -l "$jar" "$entry" >/dev/null 2>&1; then unzip -p "$jar" "$entry"; exit 0; fi
    done < <(ai_jars)
    die "entry $entry not found in Spring AI $VERSION jars."
    ;;

  resolve)
    command -v mvn >/dev/null 2>&1 || die "'mvn' is required for resolve."
    pomdir="$PROJECT_DIR"; [[ -f "$pomdir/pom.xml" ]] || pomdir="$PROJECT_DIR/backend"
    [[ -f "$pomdir/pom.xml" ]] || die "no pom.xml in $PROJECT_DIR or $PROJECT_DIR/backend"
    echo "Resolving dependencies in $pomdir (network access)..."
    (cd "$pomdir" && mvn -q -B dependency:resolve)
    echo "Done. Spring AI version: $VERSION"
    ;;

  -h|--help|help)
    usage 0
    ;;

  *)
    die "unknown command '$CMD'. Run with -h for help."
    ;;
esac
