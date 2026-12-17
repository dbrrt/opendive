# Serve the site. `just` with no target lists the recipes.

[private]
default:
    @just --list

# Serve site/ at http://127.0.0.1:4173
dev:
    python3 -m http.server --bind 127.0.0.1 --directory site 4173
