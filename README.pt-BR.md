<h1 align="center">JNLP Launcher</h1>

<p align="center">
  Abre viewers <code>.jnlp</code> de KVM Avocent / Dell em Windows atual, sem Java Web Start.
</p>

<p align="center">
  <img alt="Licença: MIT" src="https://img.shields.io/badge/licen%C3%A7a-MIT-blue.svg">
  <img alt="Plataforma: Windows" src="https://img.shields.io/badge/plataforma-Windows-0078D6.svg">
  <img alt="Java 8 ou 7" src="https://img.shields.io/badge/Java-8%20%7C%207-E76F00.svg">
  <img alt="PowerShell" src="https://img.shields.io/badge/PowerShell-5.1%2B-5391FE.svg">
  <img alt="Não precisa de admin" src="https://img.shields.io/badge/admin-n%C3%A3o%20necess%C3%A1rio-2ea44f.svg">
</p>

<p align="center">
  <a href="README.md">English</a> · <b>Português (Brasil)</b>
</p>

---

## O problema

Você clica em **Launch KVM Session** num switch Dell DSR/DSView, num console virtual de
iDRAC ou numa BMC Supermicro. O Windows baixa um `.jnlp`, o `javaws` abre, e então:

```
JNLPException[category: Erro de Segurança : Exception: null : LaunchDesc:
<jnlp spec="1.0+" codebase="http://10.0.0.10:80/viewers">
...
    at com.sun.javaws.security.JNLPSignedResourcesHelper.checkSignedResources(Unknown Source)
    at com.sun.javaws.Launcher.prepareResources(Unknown Source)
```

Não é a sua rede, não é a sua senha, não é o appliance.

Os JARs desses viewers foram assinados com **SHA1withRSA**, e as versões atuais do Java 8
trazem `SHA1` dentro de `jdk.jar.disabledAlgorithms`, em `lib/security/java.security`.
O Java não aceita mais essa assinatura, passa a tratar os JARs como **não assinados** — e
como o JNLP pede `<all-permissions/>`, o Web Start se recusa a abrir. Dá pra confirmar:

```
> jarsigner -verify -verbose:summary avctVideoV.jar
- Signed by "CN=Avocent Huntsville, LLC, ..."
    Digest algorithm: SHA1 (disabled)
    Signature algorithm: SHA1withRSA (disabled), 2048-bit key
```

O firmware do appliance está congelado e nunca será reassinado. O Java nunca vai
reabilitar SHA1.

## A abordagem

Pular o Web Start. Ler o JNLP, baixar os JARs, extrair as bibliotecas nativas e chamar a
`main-class` da aplicação direto pelo `java.exe`:

```
java -Djava.library.path=natives -cp viewer.jar;native1.jar com.vendor.kvm.Main <args>
```

`java -cp` puro **nunca verifica assinatura de JAR** — essa checagem só existe no Web Start
e no plugin do browser. Ou seja, a falha fica estruturalmente impossível, não contornada.

### Por que não as soluções de sempre

| Sugestão comum | Por que esta é melhor |
|---|---|
| Editar `java.security` e reabilitar SHA1 | Enfraquece a verificação de assinatura de *todo* app Java da máquina, exige admin, e atualizações do Java revertem sem avisar |
| Baixar o nível de segurança para Medium / Exception Site List | Removido no Java 8 atual; e não afeta `jdk.jar.disabledAlgorithms` de qualquer jeito |
| Manter um JRE antigo só pro KVM | Ainda precisa? Não — isto roda no Java 8 que você já tem |
| Instalar o OpenWebStart | Ferramenta boa, mas é mais um runtime pra implantar e manter por causa de um applet legado |

Nada aqui altera `java.security`, `HKLM`, o Java Control Panel ou suas instalações de Java.
O `javaws` continua instalado e funcionando.

## Escopo: o que resolve e o que não resolve

**Resolve** a camada JNLP/Web Start. Tudo que falha *antes do código do viewer rodar* —
assinatura rejeitada, `all-permissions` recusado, Web Start inexistente no Java 11+,
diálogos de nível de segurança, cache corrompido. O mecanismo é genérico: qualquer JNLP com
`application-desc` e `main-class` é lançado do mesmo jeito, seja qual for o fabricante.

Por estrutura, isso deve cobrir switches Avocent/Dell DSR e DSView, consoles Java de
iDRAC 6/7/8 (`com.avocent.idrac.kvm.Main`), AMI MegaRAC / Supermicro `JViewer` e HP iLO 4
Java IRC. Só o Dell 4322DS foi de fato verificado — veja [Testado com](#testado-com).

**Não resolve**, porque nada disso vive na camada JNLP:

- **Appliance que não usa JNLP.** iDRAC 9+, iLO 5+ e a maioria das BMCs modernas usam
  console HTML5. Não há o que lançar — use o navegador.
- **Token de sessão expirado.** O `password=` do `.jnlp` morre em minutos. Baixe outro.
- **Credencial, licença, firewall, limite de sessões.** iLO Advanced sem licença, porta
  5900 bloqueada, appliance no máximo de sessões simultâneas — tudo continua igual.
- **Viewer que usa a API do JNLP.** Se o applet chamar
  `ServiceManager.lookup("javax.jnlp.BasicService")`, vai estourar
  `UnavailableServiceException`, porque não existe container Web Start. Nenhum dos viewers
  testados faz isso, mas é a única falha que este desenho não tem como evitar.
- **JNLP com `<extension>` ou `applet-desc`.** Esses voltam pro `javaws`, ou seja, você
  fica onde estava.
- **Máquina só com Java 9+.** Esses viewers dependem de APIs removidas depois do Java 8.
  Instale um JRE 8.
- **Firmware velho demais para o TLS do seu Java.** `-LegacyTls` reabilita TLS 1.0/1.1 e
  costuma resolver; abaixo disso, não há o que fazer em userland.

Resumindo: se o erro fala em `checkSignedResources`, `JNLPException` ou javaws inexistente,
a correção é esta. Se a janela do viewer abre e *depois* algo falha, o problema é o
appliance ou a rede, e este projeto não muda isso.

## Requisitos

- Windows
- **Java 8 ou Java 7**, JRE ou JDK — o que você já tiver.
  O [Temurin 8](https://adoptium.net/temurin/releases/?version=8) serve e é gratuito.
  O Java 8 é preferido automaticamente, e o runtime 64-bit tem prioridade sobre o 32-bit.
- Acesso de rede ao appliance

Java 9+ não funciona: esses viewers dependem de APIs removidas depois do Java 8.

## Instalação

```powershell
git clone https://github.com/opastorello/kvm-jnlp-launcher.git
cd kvm-jnlp-launcher
.\Install.ps1
```

Isso copia o `src\` para `%LOCALAPPDATA%\JNLP-Launcher` e aponta os `.jnlp` para lá.

Se o PowerShell bloquear o script:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install.ps1
```

Depois é só **baixar um `.jnlp` e dar duplo clique**. Sem janela de console, sem Web Start,
uns dois segundos até o viewer (os JARs ficam em cache depois da primeira vez).

### O que o Install.ps1 muda

Exatamente um valor de registro, em `HKCU` — só o seu usuário, sem admin:

```
HKCU\Software\Classes\JNLPFile\shell\open\command
  antes : "...\javaws.exe" "%1"
  depois: "...\wscript.exe" "...\JNLP-Launcher\Launch-JNLP.vbs" "%1"
```

Também adiciona **Open with Java Web Start** no menu de botão direito como saída de
emergência, e guarda o handler anterior para o desinstalador restaurar exatamente.

### Desinstalação

```powershell
.\Uninstall.ps1              # restaura a associação antiga, mantém os JARs em cache
.\Uninstall.ps1 -RemoveFiles # apaga também %LOCALAPPDATA%\JNLP-Launcher
```

## Uso

O caminho normal é o duplo clique no `.jnlp`. Chamar direto também funciona:

```powershell
$L = "$env:LOCALAPPDATA\JNLP-Launcher\Launch-JNLP.ps1"

& $L viewer.jnlp                # abre
& $L                            # abre o .jnlp mais recente de Downloads
& $L viewer.jnlp -Console       # mostra o stdout/stderr do viewer
& $L viewer.jnlp -DryRun        # baixa e imprime a linha de comando, sem abrir
& $L viewer.jnlp -LegacyTls     # libera TLS 1.0/1.1 só neste processo
& $L -ListJava                  # lista os Javas encontrados e a arquitetura de cada um
& $L viewer.jnlp -JavaHome 'C:\Program Files\Java\jre1.8.0_491'
```

Cada execução acrescenta ao `%LOCALAPPDATA%\JNLP-Launcher\logs\launch.log`, com as senhas
mascaradas.

## Como funciona

1. **Faz o parse** do JNLP: `codebase`, `resources`, `property`, `argument`, `main-class`.
2. **Escolhe a JVM primeiro** — Java 8 antes do 7, 64-bit antes do 32-bit. É a arquitetura
   da JVM (lida no cabeçalho PE do `java.exe`, não a do SO) que define qual bloco
   `nativelib` vale; um JRE 32-bit não carrega DLL `Win64`.
3. **Filtra os recursos** de Windows para aquela arquitetura. O `href` pode ser relativo ao
   `codebase` ou absoluto — os dois são tratados.
4. **Baixa e cacheia** em `lib\<host>\`. Separado por host de propósito: appliances
   diferentes publicam JARs de mesmo nome com conteúdo diferente, então um cache único
   corromperia o viewer de um fabricante com o do outro.
5. **Aceita certificado self-signed** no download — BMC nunca tem cadeia válida. Se o .NET
   recusar o TLS do appliance, cai para o `curl.exe` do Windows.
6. **Extrai** os `.dll` dos JARs `nativelib` e aponta o `java.library.path` para eles.
7. **Escapa os argumentos** conforme `CommandLineToArgvW`. Isso importa: argumentos de JNLP
   contêm aspas literais, por exemplo
   `path=a:10.0.0.10,r:XXXXXX,c:0,e:1,s:"SRV-01",l:120`. Escaping ingênuo parte esse
   argumento em dois e o viewer não conecta.
8. **Lança** o `javaw.exe` desanexado, para o viewer sobreviver ao fim do script.

Se um JNLP usar algo fora desse escopo — `applet-desc`, `<extension>`, sem `main-class` —
o lançador entrega para o `javaws` em vez de falhar.

## Solução de problemas

**Aparece um diálogo "Certificado" / "Advertência - Segurança".** É o certificado
self-signed do appliance, não o Java Web Start. Aceite marcando *sempre confiar*. Se voltar
a perguntar toda sessão, o Java não está conseguindo gravar preferências — crie a chave uma
vez, num PowerShell **como administrador**:

```powershell
New-Item -Path 'HKLM:\SOFTWARE\JavaSoft\Prefs' -Force
```

**Falha de autenticação.** O `password=` dentro do `.jnlp` é um token de sessão de uso único
que expira em minutos. Gere um `.jnlp` novo na interface web do appliance. O log avisa
quando o arquivo tem mais de cinco minutos.

**Handshake TLS falha em firmware antigo.** O Java 8 desabilita TLS 1.0/1.1 por padrão. Use
`-LegacyTls`, que grava um override de `java.security` aplicado *só àquele processo* — a
configuração do JRE não é tocada.

**"No Java 8 or Java 7 runtime found."** Rode `-ListJava` para ver o que foi detectado,
instale o [Temurin 8](https://adoptium.net/temurin/releases/?version=8) ou passe `-JavaHome`.

**Duplo clique não faz nada.** Rode o mesmo arquivo com `-Console` para ver o erro; o
lançamento pela associação é sem janela e só abre diálogo quando falha.

### Não é problema do lançador, mas você vai esbarrar

**Ctrl+Alt+Del reinicia o servidor em vez de desbloquear.** O KVM só transporta as teclas;
quem decide o que elas significam é o sistema do alvo. No Linux com systemd,
`ctrl-alt-del.target` é alias de `reboot.target`, ou seja, a sequência é literalmente um
comando de reboot. No Windows ela desbloqueia normalmente — se um alvo Windows reinicia,
ele não estava na tela de logon, e sim em POST/BIOS, onde Ctrl+Alt+Del é warm reset por
definição.

Desative em cada host Linux:

```bash
sudo systemctl mask ctrl-alt-del.target
sudo systemctl daemon-reload
systemctl status ctrl-alt-del.target    # deve aparecer "masked"
```

Confira também o nível do kernel. Se este valor for `1`, o kernel reinicia na hora sem
consultar o init, e mascarar o target não muda nada:

```bash
cat /proc/sys/kernel/ctrl-alt-del       # 0 = init decide | 1 = reset imediato
sudo sysctl -w kernel.ctrl-alt-del=0
echo 'kernel.ctrl-alt-del = 0' | sudo tee /etc/sysctl.d/99-no-cad.conf
```

Em init pré-systemd, comente a linha `ca::ctrlaltdel:/sbin/shutdown -r now` no
`/etc/inittab`. Mesmo com o target mascarado, o systemd ainda força reboot com sete
Ctrl+Alt+Del em dois segundos — então não martele a tecla.

**Ctrl+Alt+Del não faz absolutamente nada.** Apertar no seu próprio teclado nunca chega ao
alvo: o Windows intercepta localmente como Secure Attention Sequence. Mande pelo menu
**Macros** do viewer.

## Testado com

| Appliance | Viewer | Resultado |
|---|---|---|
| Switch Dell 4322DS (Avocent) | `avctVideoV.jar` 5.04.04 build 454, `com.avocent.msd.kvm.Main` | Funciona no Java 8u491 e no 7u80 |

Relatos de outros appliances são bem-vindos — abra uma issue com a estrutura do JNLP
(**sem credenciais, tokens, hostnames e IPs**).

## Notas de segurança

- Arquivos `.jnlp` contêm usuário e token de sessão em texto claro. Estão no `.gitignore`
  deste repositório; não anexe um numa issue sem limpar antes.
- O lançador ignora validação de certificado TLS de propósito *ao baixar os JARs do
  appliance*, porque certificado de BMC é self-signed por natureza. Numa rede de gerência
  isso é o mesmo que o cliente oficial de cada fabricante faz. Não afeta nada mais na sua
  máquina.
- Rodar código não assinado vindo do appliance é exatamente o que o Web Start já fazia aqui
  — a assinatura já estava sendo ignorada, só que ruidosamente.

## Licença

MIT — veja [LICENSE](LICENSE).
