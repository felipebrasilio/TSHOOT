# Tshoot de Rede 🚀

**Ferramenta Profissional de Diagnóstico de Rede e Troubleshooting para Windows (PowerShell 5.1+)**

`Tshoot de Rede` é um utilitário corporativo completo desenvolvido para equipes de **Service Desk N1, N2 e Infraestrutura de TI**. Ele automatiza a coleta de inventário de hardware/sistema/rede, executa testes avançados de conectividade e análise de portas, infere causas raízes de problemas através de um **Mecanismo de Diagnóstico Inteligente**, efetua **Print Screen automático** das pastas abertas dos servidores e exporta um **relatório único em formato `.TXT`** no padrão `Tshoot_<HOSTNAME>.txt` na própria pasta do script.

---

## 🚀 Como Executar

### 1. Forma mais simples (Duplo-clique)
Dê um duplo-clique no arquivo **`Executar_Tshoot.bat`**, digite `1` e pressione ENTER.

O script rodará diretamente, coletando todos os dados e salvando o relatório `.txt` (`Tshoot_<HOSTNAME>.txt`) e as capturas de tela `FileServer.png` e `PrintServer.png` na mesma pasta.

---

## ⚙️ Onde Alterar o File Server e Print Server

Você pode personalizar os servidores no arquivo `TshootConfig.json`:
```json
{
  "DataFile": "\\\\meu-servidor-arquivos\\File_Server",
  "PrintServer": "\\\\meu-servidor-impressao"
}
```

---

## 📸 Capturas de Tela Automáticas (Print Screen)
Se os compartilhamentos estiverem acessíveis, o script abre as janelas e gera automaticamente:
- **`FileServer.png`**: Captura de tela da pasta do File Server (Servidor de Arquivos).
- **`PrintServer.png`**: Captura de tela da pasta do Print Server (Servidor de Impressão).

---

## 📄 Termos em TI: Server vs Serve
O termo correto em Tecnologia da Informação (TI) é **Server** (com "R" no final).
Exemplos: *File Server* (Servidor de Arquivos), *Print Server* (Servidor de Impressão).

---

## 👨‍💻 Autor & Suporte

Desenvolvido pela equipe de Infraestrutura e Redes HSP (**HSP Infrastructure & Network Team**).
Licenciado sob os termos da licença [MIT](LICENSE).
