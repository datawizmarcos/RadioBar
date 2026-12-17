# RadioBar

Player de rádios da internet para macOS, na barra de menus e em janela própria — no estilo do radios.com.br.

- Rádios do mundo todo: escolha o país (Brasil por padrão) ou "Mundo todo"
- Filtro por estado/região do país escolhido e por gênero
- Busca pelo nome dentro do país escolhido ou no mundo todo
- Favoritas e recentes, salvas entre aberturas do app
- Nome da música tocando (quando a rádio envia), volume e tocar/parar (⌘P)

As rádios vêm do diretório aberto [radio-browser.info](https://www.radio-browser.info).

## Compilar

Requer macOS 14+ e Xcode instalado.

```bash
./build.sh
cp -R build/RadioBar.app ~/Applications/
open ~/Applications/RadioBar.app
```

O ícone é gerado por `make_icon.swift` e já está em `Resources/AppIcon.icns`.
