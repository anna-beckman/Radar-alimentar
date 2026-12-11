# Radar Alimentar PC (CAISANMapper Desktop)

Aplicativo desktop (Windows e Linux) em Python para **receber, visualizar, editar (com Desfazer/Refazer), mesclar e exportar** os dados coletados pelo app **Radar Alimentar** no **Android (Samsung)** e **iPhone (iOS)**.

## Como executar (sem instalar dependências!)

### Windows
- Dê duplo clique em **`Iniciar_Radar_PC.bat`** (abre em janela desktop própria sem barra de navegador usando Edge App Mode).
- Para gerar um **`.exe` nativo independente** (`RadarAlimentarPC.exe`), execute **`build_windows.bat`** em um PC Windows com Python 3.10+.

### Linux
```bash
chmod +x iniciar.sh
./iniciar.sh
```
*(Ou `python3 app.py`.)*

## Como transferir dados do celular para o PC

### 1. Via Hotspot / Wi-Fi (Android e iPhone — sem cabo!)
1. Abra o **Radar Alimentar PC** e ligue o **Hotspot** do computador (há um botão de atalho no topo).
2. Conecte o celular (Samsung ou iPhone) ao Hotspot do PC e clique em **Atualizar IP**.
3. Aponte a câmera do celular para o **QR Code** na tela do PC (abre `/enviar`).
4. **Modo mais rápido (2 toques):** no Radar Alimentar, vá em **Relatórios → Exportar → Copiar JSON Completo**, cole na caixa de texto no celular e toque em **Enviar para o PC**.
5. **Modo arquivo:** também pode enviar direto o `.ZIP`, `.JSON`, `.GeoJSON` ou `.CSV`.

### 2. Via Cabo USB (Android e iPhone)
- **Samsung (Android):** ao exportar no app, os arquivos ficam em `Armazenamento interno/Android/data/com.example.radaralimentar/files/radar_alimentar_exports/`.
- **iPhone (iOS):** aparecem em **Arquivos → No Meu iPhone → Radar Alimentar** (e via cabo USB no app *Dispositivos Apple* / *iTunes* / *Finder*).
- No **Radar Alimentar PC**, arraste e solte o arquivo na área de importação ou clique em **Importar do Cabo USB / Arquivo**.

## Recursos no PC
- **Desfazer (`Ctrl+Z`) e Refazer (`Ctrl+Y`)** para todas as edições, exclusões e importações, com histórico persistido no SQLite.
- **Mesclagem inteligente sem duplicatas** para juntar coletas de vários celulares/dias.
- **Mapa interativo** (OpenStreetMap online + visualização geográfica offline quando o PC estiver só no hotspot sem internet).
- **Edição completa** de pins, endereços, respostas de questionários e notas de campo.
- **Exportação consolidada** em `.ZIP`, `.CSV` (Excel PT-BR), `.JSON` e `.GeoJSON` (QGIS).
