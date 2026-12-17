# RadioBar

Player de rádios da internet para macOS, na barra de menus e em janela própria — no estilo do radios.com.br.

- Rádios mais ouvidas do Brasil, com filtro por estado e por gênero
- Busca pelo nome (Brasil ou mundo todo)
- Favoritas e recentes, salvas entre aberturas do app
- Nome da música tocando (quando a rádio envia), volume e play/stop (barra de espaço)

As rádios vêm do diretório aberto [radio-browser.info](https://www.radio-browser.info).

## Compilar

Requer macOS 14+ e Xcode instalado.

```bash
./build.sh
cp -R build/RadioBar.app ~/Applications/
open ~/Applications/RadioBar.app
```

O ícone é gerado por `make_icon.swift` e já está em `Resources/AppIcon.icns`.
