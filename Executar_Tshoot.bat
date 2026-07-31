@echo off
TITLE Tshoot de Rede - Diagnostico Corporativo
COLOR 0A
CLS

:MENU
CLS
echo ============================================================================
echo                     TSHOOT DE REDE - DIAGNOSTICO AUTOMATICO                  
echo ============================================================================
echo.
echo  [1] Iniciar Teste de Rede e Gerar Relatorio TXT
echo  [2] Sair
echo.
echo ============================================================================
set /p OPCAO=" Aperte 1 para iniciar o teste (ou 2 para sair): "

if "%OPCAO%"=="1" goto EXECUTAR
if "%OPCAO%"=="2" goto SAIR

echo.
echo Opcao invalida! Pressione 1 para iniciar ou 2 para sair.
timeout /t 2 > nul
goto MENU

:EXECUTAR
CLS
echo.
echo Executando testes de conectividade... Aguarde por favor.
echo.

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0TshootProHSP.ps1"

echo.
echo ============================================================================
echo Execucao finalizada com sucesso!
echo Pressione qualquer tecla para fechar esta janela.
echo ============================================================================
pause > nul
exit

:SAIR
exit
