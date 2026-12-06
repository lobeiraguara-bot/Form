--[[
  FORMA TRANSFORMADA v4 — um único LocalScript (cliente puro: sem Script de servidor, sem pastas, sem assets)
  Tudo sai do código: GUI, pose, asas, partículas e câmera. Liga/desliga com o botão ou com a tecla F.

  1) ANIMAÇÕES 1, 2 e 3 = três camadas independentes, todas ligadas ao mesmo tempo
     (os botões ANIM 1/2/3 ligam e desligam cada uma sozinha, para testar):
       ANIM 1  escreve a pose nas juntas: no RenderStepped (último a mexer antes do desenho) e de novo no
               Stepped (garantia extra para rigs com AnimationConstraint)
       ANIM 2  silencia tracks: desliga o script Animate, zera o peso de tudo que estiver tocando e barra
               qualquer track nova assim que ela começa
       ANIM 3  solta o Animator do Humanoid e devolve ao desligar
     Na v3 as três eram uma escada 1 -> 2 -> 3: o 3 tirava o Animator do lugar e o 2 só enxergava Animator
     que ainda tivesse pai, então o último anulava o anterior. E "Animator.Enabled" nem existe na API do
     Roblox, então o plano B do 3 era sempre Parent = nil. Agora cada camada só mexe no que é dela.

  2) ASAS GIGANTES, pena por pena: esqueleto de 3 ossos (úmero, antebraço, mão) que se desdobra; primárias,
     secundárias, tercárias, 3 fileiras de coberteiras, alula e penugem. Cada pena tem 1 a 3 segmentos
     curvados (no plano e para frente), torção, nervura central e cor em degradê até a ponta.

  3) TRANSFORMAÇÃO: carga (agacha, treme, energia converge nas costas) -> pose de poder com movimento
     travado -> ESTOURO (flash, onda de choque, explosão nas costas, câmera) -> as asas brotam do zero com
     mola elástica, pena por pena -> auréola de espadas sobe -> movimento destravado.
]]

-- ============ CONFIGURAÇÃO ============
local CONFIG = {
	Cor        = Color3.fromRGB(170, 120, 255), -- círculo, luz, partículas e aura
	CorAsa     = Color3.fromRGB(238, 238, 255), -- penas
	CorPonta   = Color3.fromRGB(196, 150, 255), -- brilho nas pontas das primárias
	CorEspada  = Color3.fromRGB(200, 220, 255),
	QtdEspadas = 10,

	QtdAsas     = 4,  -- 2 = só o par gigante | 4 = par gigante + par menor embaixo
	EscalaAsas  = 1,  -- 1 = gigante (cerca de 14 studs para cada lado) | 1.3 = colossal
	Detalhe     = 3,  -- 1 leve | 2 médio | 3 máximo (mais penas, mais segmentos, nervuras)
	LarguraPena = 1,  -- multiplicador da largura das penas

	WalkSpeed      = 18,   -- velocidade depois da cena; <= 0 mantém a original
	TravaMovimento = true, -- trava andar/pular durante a pose de poder
	CameraCinema   = true, -- tremor, zoom, blur e tint durante a cena
	SoundId        = "",   -- impacto, ex.: "rbxassetid://123"; vazio = sem som
	SomCarga       = "",   -- opcional; vazio = reusa o SoundId grave (PlaybackSpeed 0.5)

	InclinacaoLamina = 148, -- graus a partir do eixo "para baixo" (148 => 32° da vertical)
}

-- ============ SERVIÇOS ============
local Players      = game:GetService("Players")
local RunService   = game:GetService("RunService")
local UIS          = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Debris       = game:GetService("Debris")
local Lighting     = game:GetService("Lighting")

local player = Players.LocalPlayer
local rad, sin, cos, clamp, abs = math.rad, math.sin, math.cos, math.clamp, math.abs

local NOME_POSE = "FormaPose"
local NOMES_CAMADA = {"escrever a pose", "silenciar tracks", "soltar o Animator"}
local VERMELHO = Color3.fromRGB(255, 110, 110)
local AMARELO  = Color3.fromRGB(255, 220, 110)
local BRANCO   = Color3.new(1, 1, 1)
local SP, NEON = Enum.Material.SmoothPlastic, Enum.Material.Neon

-- Tempos da cena (s): carga 0 -> pico | ESTOURO no pico | asas brotam | auréola sobe | destrava | fim
local T = {pico = 1.95, asas = 2.0, aureola = 2.6, destrava = 3.1, fim = 3.4}

-- ============ ESTADO ============
local E = {
	ativo = false, saida = nil,
	char = nil, hum = nil, hrp = nil, r6 = false,
	fx = {}, conexoes = {}, rayParams = nil,
	juntas = {}, animate = nil, animateOrig = true, orig = nil, travado = false,
	animators = {}, animOff = {},
	camada = {true, true, true},
	asas = {}, aureola = nil, discoExt = nil, discoInt = nil, ondas = {},
	gCirculo = {},
	partsAsas = {}, partsAureola = {}, beams = {}, bP = {}, bC = {},
	luz = nil, highlight = nil, blur = nil, cc = nil,
	pilar = nil, esfera = nil, fonteCostas = nil, fonteChao = nil,
	peCarga = nil, peFaiscas = nil, peAura = nil, peChao = nil,
	emissoresAsas = {}, emissoresOn = false, penas = {},
	soloDy = -3, soloNormal = Vector3.yAxis,
	erros = 0, primeiroErro = nil, frame = 0, mov = 0, t0 = 0, t = 0, corpoDy = 0, kS = 1,
	fEstouro = false, fAureola = false, fDestrava = false, fFim = false,
	shakeT0 = nil, fovBase = nil, fovTocado = false, goteira = 0,
	nParts = 0,
}

-- Mapa de juntas: nome -> {papel, lado (1 direito / -1 esquerdo / 0 centro)}
-- Cobre R15 e R6, Motor6D ou AnimationConstraint
local MAPA = {
	LeftShoulder = {"ombro", -1}, RightShoulder = {"ombro", 1},
	["Left Shoulder"] = {"ombro", -1}, ["Right Shoulder"] = {"ombro", 1},
	LeftElbow = {"cotovelo", -1}, RightElbow = {"cotovelo", 1},
	LeftHip = {"quadril", -1}, RightHip = {"quadril", 1},
	["Left Hip"] = {"quadril", -1}, ["Right Hip"] = {"quadril", 1},
	LeftKnee = {"joelho", -1}, RightKnee = {"joelho", 1},
	Neck = {"pescoco", 0}, Waist = {"cintura", 0}, RootJoint = {"raiz", 0},
	-- sem isto, pulso e tornozelo ficariam congelados no último quadro do Animator
	LeftWrist = {"neutro", -1}, RightWrist = {"neutro", 1},
	LeftAnkle = {"neutro", -1}, RightAnkle = {"neutro", 1},
}

-- ============ UTILIDADES ============
local function jit(a) return (math.random() - 0.5) * 2 * a end
local function lerp(a, b, t) return a + (b - a) * t end
local function ss(a, b, x) -- smoothstep
	local u = clamp((x - a) / (b - a), 0, 1)
	return u * u * (3 - 2 * u)
end

local EASE = {
	lin  = function(x) return x end,
	sine = function(x) return 0.5 - 0.5 * cos(math.pi * x) end,
	out  = function(x) return 1 - (1 - x) ^ 3 end,
	["in"] = function(x) return x * x end,
}

-- Mola elástica 0 -> 1: parte com velocidade zero, passa ~13% do alvo e assenta (resposta ao degrau
-- de um sistema de 2ª ordem subamortecido). Fora de [0,1] fica travada em 0 ou 1.
local function mola(x)
	if x <= 0 then return 0 end
	if x >= 1 then return 1 end
	local a, b = 6.2, 9.5
	return 1 - math.exp(-a * x) * (cos(b * x) + (a / b) * sin(b * x))
end

-- Interpola um canal por keyframes {tempo, valor, easing do trecho que CHEGA nele}
local function kf(keys, t)
	if t <= keys[1][1] then return keys[1][2] end
	for i = 2, #keys do
		local k0, k1 = keys[i - 1], keys[i]
		if t <= k1[1] then
			local a = (t - k0[1]) / (k1[1] - k0[1])
			return k0[2] + (k1[2] - k0[2]) * EASE[k1[3] or "sine"](a)
		end
	end
	return keys[#keys][2]
end

-- Canais da pose (tempos em s; ângulos em graus)
-- carga 0-1.55 (agacha, braços atrás, tremor) | solta 1.55-1.95 (levanta, abre em V) | assenta até 3.4
local K = {
	crouch = {{0, 0}, {0.35, 0.25, "sine"}, {1.25, 1, "sine"}, {1.55, 1.15, "sine"}, {1.95, -0.6, "out"}, {2.5, 0, "sine"}},
	armB   = {{0, 0}, {1.25, -32, "sine"}, {1.55, -38, "sine"}, {1.95, 4, "out"}, {2.6, 10, "sine"}, {3.4, 10, "lin"}},
	armC   = {{0, 8}, {1.25, 18, "sine"}, {1.55, 22, "sine"}, {1.95, 128, "out"}, {2.6, 118, "sine"}, {3.4, 112, "sine"}},
	elb    = {{0, 10}, {1.25, 75, "sine"}, {1.55, 85, "sine"}, {1.95, 5, "out"}, {2.6, 12, "sine"}, {3.4, 16, "sine"}},
	pitch  = {{0, 0}, {1.25, -24, "sine"}, {1.55, -28, "sine"}, {1.95, 34, "out"}, {2.6, 16, "sine"}, {3.4, 10, "sine"}},
	waist  = {{0, 0}, {1.25, -14, "sine"}, {1.55, -18, "sine"}, {1.95, 18, "out"}, {2.6, 6, "sine"}, {3.4, 4, "sine"}},
	roll   = {{0, 0}, {2.5, 0, "lin"}, {3.4, 14, "sine"}},
	trem   = {{0, 0.02}, {1.25, 0.18, "in"}, {1.55, 0.26, "lin"}, {1.95, 0.05, "out"}, {3.4, 0.03, "sine"}},
	lev    = {{0, 0}, {1.95, 0, "lin"}, {2.7, 1, "out"}, {3.4, 1, "lin"}},
}

-- Espelha um CFrame no eixo X (conjugação: continua sendo rotação própria)
local function espelhar(cf)
	local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	return CFrame.new(-x, y, z, r00, -r01, -r02, -r10, r11, r12, -r20, r21, r22)
end

-- Atribui propriedades sem quebrar se alguma não existir nesta versão do Roblox
local function props(inst, lista)
	for nome, v in pairs(lista) do
		pcall(function() (inst :: any)[nome] = v end)
	end
	return inst
end

-- Se o script rodar de novo (respawn em StarterCharacterScripts), desfaz a execução anterior
local COMP = (typeof(shared) == "table") and shared or nil
if COMP and COMP.__FormaV4_limpar then pcall(COMP.__FormaV4_limpar) end
local globais = {} -- conexões do script inteiro (não da forma)

-- ============ GUI ============
local pgui = player:WaitForChild("PlayerGui")
local antiga = pgui:FindFirstChild("FormaGui")
if antiga then antiga:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "FormaGui"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 50
gui.Parent = pgui

local flashFrame = Instance.new("Frame")
flashFrame.Name = "Flash"
flashFrame.Size = UDim2.fromScale(1, 1)
flashFrame.BackgroundColor3 = BRANCO
flashFrame.BackgroundTransparency = 1
flashFrame.BorderSizePixel = 0
flashFrame.ZIndex = 100
flashFrame.Parent = gui

local function enfeitar(obj, raio, corBorda)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, raio)
	c.Parent = obj
	if corBorda then
		local s = Instance.new("UIStroke")
		s.Color = corBorda
		s.Thickness = 2
		s.Parent = obj
	end
end

local botao = Instance.new("TextButton")
botao.Name = "Botao"
botao.AnchorPoint = Vector2.new(0.5, 1)
botao.Position = UDim2.new(0.5, 0, 1, -30)
botao.Size = UDim2.fromOffset(210, 52)
botao.BackgroundColor3 = Color3.fromRGB(70, 50, 150)
botao.TextColor3 = BRANCO
botao.Font = Enum.Font.GothamBold
botao.TextSize = 20
botao.Text = "TRANSFORMAR"
botao.ZIndex = 10
botao.Parent = gui
enfeitar(botao, 12, CONFIG.Cor)

local statusLabel = Instance.new("TextLabel")
statusLabel.Name = "Status"
statusLabel.AnchorPoint = Vector2.new(0.5, 1)
statusLabel.Position = UDim2.new(0.5, 0, 1, -92)
statusLabel.Size = UDim2.fromOffset(340, 34)
statusLabel.BackgroundColor3 = Color3.new(0, 0, 0)
statusLabel.BackgroundTransparency = 0.35
statusLabel.TextColor3 = BRANCO
statusLabel.Font = Enum.Font.Gotham
statusLabel.TextSize = 14
statusLabel.TextWrapped = true
statusLabel.Text = ""
statusLabel.Visible = false
statusLabel.ZIndex = 10
statusLabel.Parent = gui
enfeitar(statusLabel, 8)

-- Três chaves, uma por camada de animação (aparecem enquanto a forma está ativa)
local chipsFrame = Instance.new("Frame")
chipsFrame.Name = "Camadas"
chipsFrame.AnchorPoint = Vector2.new(0.5, 1)
chipsFrame.Position = UDim2.new(0.5, 0, 1, -132)
chipsFrame.Size = UDim2.fromOffset(300, 34)
chipsFrame.BackgroundTransparency = 1
chipsFrame.Visible = false
chipsFrame.ZIndex = 10
chipsFrame.Parent = gui
do
	local lay = Instance.new("UIListLayout")
	lay.FillDirection = Enum.FillDirection.Horizontal
	lay.HorizontalAlignment = Enum.HorizontalAlignment.Center
	lay.Padding = UDim.new(0, 8)
	lay.Parent = chipsFrame
end
local chips = {}
for i = 1, 3 do
	local b = Instance.new("TextButton")
	b.Name = "Anim" .. i
	b.LayoutOrder = i
	b.Size = UDim2.fromOffset(92, 34)
	b.Font = Enum.Font.GothamBold
	b.TextSize = 13
	b.TextColor3 = BRANCO
	b.BackgroundColor3 = Color3.fromRGB(70, 60, 170)
	b.ZIndex = 10
	b.Parent = chipsFrame
	enfeitar(b, 8, CONFIG.Cor)
	chips[i] = b
end

local textoPadrao
local statusSeq = 0
local function setStatus(msg, cor, dur)
	statusSeq += 1
	local meu = statusSeq
	if not msg or msg == "" then
		statusLabel.Visible = false
		return
	end
	statusLabel.Text = msg
	statusLabel.TextColor3 = cor or BRANCO
	statusLabel.Visible = true
	if dur then
		task.delay(dur, function()
			if statusSeq == meu then
				statusLabel.Text = textoPadrao()
				statusLabel.TextColor3 = BRANCO
				statusLabel.Visible = E.ativo
			end
		end)
	end
end

textoPadrao = function()
	if not E.ativo then return "" end
	local c = E.camada
	return ("%s | anim 1:%s 2:%s 3:%s"):format(
		E.fFim and "forma ativa" or "transformando...",
		c[1] and "on" or "off", c[2] and "on" or "off", c[3] and "on" or "off")
end

local function atualizarChips()
	for i = 1, 3 do
		local on = E.camada[i]
		chips[i].Text = "ANIM " .. i .. (on and "  ON" or "  OFF")
		chips[i].BackgroundColor3 = on and Color3.fromRGB(70, 60, 170) or Color3.fromRGB(52, 52, 66)
		chips[i].TextTransparency = on and 0 or 0.4
	end
	chipsFrame.Visible = E.ativo
end

local function atualizarBotao()
	if E.saida then
		botao.Text = "..."
	else
		botao.Text = E.ativo and "REVERTER" or "TRANSFORMAR"
	end
	botao.BackgroundColor3 = E.ativo and Color3.fromRGB(120, 40, 70) or Color3.fromRGB(70, 50, 150)
	atualizarChips()
end

local function flash(transp0, dur)
	flashFrame.BackgroundTransparency = transp0
	TweenService:Create(flashFrame, TweenInfo.new(dur, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{BackgroundTransparency = 1}):Play()
end

local function tocar(id, vol, vel)
	if not id or id == "" or not E.hrp then return end
	local s = Instance.new("Sound")
	s.SoundId = id
	s.Volume = vol or 1
	s.PlaybackSpeed = vel or 1
	s.Parent = E.hrp
	s:Play()
	Debris:AddItem(s, 6)
end

-- ============ CAMADAS DE ANIMAÇÃO (1, 2 e 3 — independentes) ============
-- Cada camada tem o próprio liga/desliga e só mexe no que é dela:
--   1 -> Transform das juntas        (aplicarPose / reaplicarPose)
--   2 -> script Animate + tracks     (silenciar / hook de AnimationPlayed)
--   3 -> Parent do Animator          (soltar / devolver)
-- A camada 2 guarda referência de TODO Animator, esteja ele no Humanoid ou solto pela camada 3.

local function silenciar(an)
	local ok, tracks = pcall(function() return an:GetPlayingAnimationTracks() end)
	if not ok or not tracks then return end
	for _, tr in ipairs(tracks) do
		pcall(function()
			tr:AdjustWeight(0, 0)
			tr:Stop(0)
		end)
	end
end

local function registrarAnimator(an)
	for _, a in ipairs(E.animators) do
		if a == an then return end
	end
	table.insert(E.animators, an)
	local ok, con = pcall(function()
		return an.AnimationPlayed:Connect(function(tr)
			if E.ativo and E.camada[2] then
				pcall(function()
					tr:AdjustWeight(0, 0)
					tr:Stop(0)
				end)
			end
		end)
	end)
	if ok and con then table.insert(E.conexoes, con) end
end

-- Leva o mundo ao estado que E.camada pede (idempotente)
local function aplicarCamadas()
	if not E.ativo then return end
	local an = E.animate
	if an then
		local alvo = false
		if not E.camada[2] then alvo = E.animateOrig end
		pcall(function()
			if an.Enabled ~= alvo then an.Enabled = alvo end
		end)
	end
	for _, a in ipairs(E.animators) do
		if E.camada[3] then
			if a.Parent and not E.animOff[a] then
				E.animOff[a] = a.Parent
				pcall(function() a.Parent = nil end)
			end
		else
			local pai = E.animOff[a]
			if pai then
				E.animOff[a] = nil
				if pai.Parent then pcall(function() a.Parent = pai end) end
			end
		end
	end
end

local function definirCamada(i, v)
	E.camada[i] = v
	if i == 1 and not v then
		-- soltou a pose: devolve as juntas ao neutro uma vez
		for _, j in ipairs(E.juntas) do
			j.escrito = nil
			pcall(function() j.junta.Transform = CFrame.new() end)
		end
	end
	aplicarCamadas()
	atualizarChips()
	setStatus(("anim %d (%s): %s"):format(i, NOMES_CAMADA[i], v and "ligada" or "desligada"),
		v and BRANCO or AMARELO, 2.5)
end

-- ============ PARTES ============
local function novaParte(classe, tam, cor, transp, mat, pai)
	local p = Instance.new(classe)
	p.Size = tam
	p.Color = cor
	p.Transparency = transp
	p.Material = mat
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = pai
	E.nParts += 1
	return p
end

-- Elipsoide de verdade: Part + SpecialMesh "Sphere" (a malha acompanha o Size do Part)
local function elipsoide(tam, cor, transp, mat, pai)
	local p = novaParte("Part", tam, cor, transp, mat, pai)
	local m = Instance.new("SpecialMesh")
	m.MeshType = Enum.MeshType.Sphere
	m.Parent = p
	return p
end

local function setVis(lista, v)
	for _, p in ipairs(lista) do
		p.LocalTransparencyModifier = v and 0 or 1
	end
end

-- Registra a parte na lista do BulkMoveTo e devolve o índice dela
local function regParte(p)
	table.insert(E.partsAsas, p)
	table.insert(E.bP, p)
	table.insert(E.bC, CFrame.new())
	return #E.bP
end

local function emissor(pai, lista)
	local pe = Instance.new("ParticleEmitter")
	pe.Rate = 0
	props(pe, lista)
	pe.Parent = pai
	return pe
end

local function seq(...) -- NumberSequence a partir de pares (tempo, valor)
	local a = {...}
	local kp = {}
	for i = 1, #a, 2 do
		table.insert(kp, NumberSequenceKeypoint.new(a[i], a[i + 1]))
	end
	return NumberSequence.new(kp)
end

-- ============ ASAS: PENA POR PENA ============
local CLARO  = CONFIG.CorAsa
local SOMBRA = CLARO:Lerp(Color3.new(0.12, 0.10, 0.26), 0.55)
local MEDIO  = CLARO:Lerp(SOMBRA, 0.35)

-- Detalhe: quantidade de penas por camada e se leva nervura central
local DET = {
	[1] = {prim = 8,  sec = 8,  terc = 3, segP = 2, segS = 1, mc = false, lc = false, alula = 2, down = 6,  rachis = false},
	[2] = {prim = 10, sec = 12, terc = 4, segP = 3, segS = 2, mc = true,  lc = false, alula = 3, down = 10, rachis = false},
	[3] = {prim = 10, sec = 14, terc = 6, segP = 3, segS = 2, mc = true,  lc = true,  alula = 3, down = 14, rachis = true},
}
-- Por número de segmentos: fração do comprimento, largura relativa e fração da curvatura de cada segmento
local FRAC = {[1] = {1},    [2] = {0.52, 0.48}, [3] = {0.34, 0.36, 0.30}}
local PERF = {[1] = {1},    [2] = {1, 0.68},    [3] = {0.95, 1, 0.58}}
local CURL = {[1] = {1},    [2] = {0.35, 0.65}, [3] = {0.15, 0.35, 0.5}}

-- Esqueleto e leque de cada par. Ângulos em graus, medidos de +Y (cima) para +X (fora).
--   L  = comprimento dos ossos (úmero, antebraço, mão)    aA = ossos abertos    aF = ossos fechados
--   pA = leque das primárias (ponta -> dentro)  sA = secundárias (pulso -> cotovelo)  tA = tercárias
local TIER = {
	[1] = {esc = 1,    L = {3.4, 5.2, 4.8}, aA = {30, 50, 96},    aF = {14, 158, 172},
	       pA0 = 110, pA1 = 166, sA0 = 164, sA1 = 184, tA0 = 186, tA1 = 172, Lp = 7.0, Ls = 6.2, Lt = 3.4,
	       ox = 0.5, oy = 1.2, oy6 = 0.85, oz = 0.6, yaw = 24, pitch = 12},
	[2] = {esc = 0.62, L = {2.6, 4.0, 3.6}, aA = {108, 122, 138}, aF = {150, 165, 175},
	       pA0 = 128, pA1 = 168, sA0 = 170, sA1 = 184, tA0 = 186, tA1 = 176, Lp = 6.0, Ls = 5.2, Lt = 3.0,
	       ox = 0.45, oy = 0.45, oy6 = 0.1, oz = 0.55, yaw = 32, pitch = 22},
}

-- Cor de uma pena em função de t (0 = base, 1 = ponta): sombra na raiz, branco no meio, lavanda na ponta
local function corPena(kind, rnd)
	local jt = rnd:NextNumber(0, 0.09)
	local bruma = Color3.new(0.78, 0.8, 0.96)
	return function(t)
		local c
		if kind == "prim" then
			c = MEDIO:Lerp(CLARO, ss(0, 0.35, t)):Lerp(CONFIG.CorPonta, ss(0.5, 1, t) * 0.6)
		elseif kind == "sec" then
			c = MEDIO:Lerp(CLARO, ss(0, 0.45, t)):Lerp(CONFIG.CorPonta, ss(0.65, 1, t) * 0.28)
		elseif kind == "terc" then
			c = MEDIO:Lerp(CLARO, ss(0, 0.6, t))
		elseif kind == "gc" then
			c = CLARO:Lerp(MEDIO, 0.15)
		elseif kind == "lc" then
			c = CLARO:Lerp(BRANCO, 0.4)
		elseif kind == "alula" then
			c = CONFIG.CorPonta:Lerp(CLARO, 0.45)
		elseif kind == "down" then
			c = BRANCO:Lerp(CONFIG.CorPonta, 0.08)
		else
			c = CLARO
		end
		return c:Lerp(bruma, jt)
	end
end

-- Cria os segmentos (partes) de uma pena e guarda tudo que o loop precisa para posicioná-la
local function criarPena(w, m, sp)
	local ns = sp.nseg
	local fr, pf, cu = FRAC[ns], PERF[ns], CURL[ns]
	local f = {
		bone = sp.bone, s = sp.s, aA = sp.aA, aF = sp.aF, curl = sp.curl, cup = sp.cup, twist = sp.twist,
		z = sp.z, delay = sp.delay, dur = sp.dur or 0.85, rip = sp.rip, lag = sp.lag,
		ox = sp.ox or 0, oy = sp.oy or 0, nseg = ns, cu = cu, lastSc = -1, segs = {},
	}
	for j = 1, ns do
		local tj = (j - 0.5) / ns
		local wj = sp.wid * pf[j]
		local lj = sp.len * fr[j]
		local s0 = Vector3.new(wj, lj * sp.ov, sp.thick)
		local p = elipsoide(s0, sp.cor(tj), sp.transp, SP, m)
		local seg = {p = p, ip = regParte(p), l = lj, s0 = s0}
		if sp.rachis then
			local rw = 0.05 + 0.03 * (1 - tj)
			local rs0 = Vector3.new(rw, lj * 1.02, rw)
			local r = novaParte("Part", rs0, sp.corR, 0.15, NEON, m)
			seg.r, seg.ir, seg.rs0, seg.zr = r, regParte(r), rs0, sp.thick * 0.5 + rw * 0.35
		end
		f.segs[j] = seg
	end
	table.insert(w.penas, f)
	return f
end

-- Constrói uma asa inteira. i = 1,2 (par gigante, direita/esquerda) e 3,4 (par menor de baixo)
local function criarAsa(i)
	local tier = math.ceil(i / 2)
	local lado = (i % 2 == 1) and 1 or -1
	local P = TIER[math.min(tier, 2)]
	local det = DET[clamp(CONFIG.Detalhe - ((tier > 1) and 1 or 0), 1, 3)]
	local rnd = Random.new(7919 * i + 13)
	local LW = CONFIG.LarguraPena

	local m = Instance.new("Model")
	m.Name = "Asa" .. i
	m.Parent = workspace
	table.insert(E.fx, m)

	local w = {
		lado = lado, tier = tier, k = CONFIG.EscalaAsas * P.esc, model = m,
		penas = {}, PX = {0, 0, 0, 0}, PY = {0, 0, 0, 0}, ANG = {0, 0, 0}, ossos = {}, orbes = {},
		L = P.L, aA = P.aA, aF = P.aF,
		fase = (tier - 1) * 0.9 + ((lado < 0) and 0.35 or 0),
		ox = P.ox, oy = E.r6 and P.oy6 or P.oy, oz = P.oz,
		yaw = rad(P.yaw), pitch = rad(P.pitch), luz = nil,
	}
	local corR = CLARO:Lerp(CONFIG.CorPonta, 0.35):Lerp(BRANCO, 0.25)
	local voo = {} -- penas de voo, da ponta da asa para dentro (base das coberteiras)

	-- Primárias (mão): leque aberto, as de fora mais estreitas e mais curvas
	local np = det.prim
	for n = 1, np do
		local u = (n - 1) / math.max(1, np - 1) -- 0 = mais externa ... 1 = mais interna
		local prof = (u <= 0.3) and (0.86 + 0.14 * sin(math.pi * 0.5 * u / 0.3))
			or (1 - 0.22 * ((u - 0.3) / 0.7) ^ 1.3)
		local sp = {
			kind = "prim", bone = 3, s = 1 - 0.95 * u,
			aA = lerp(P.pA0, P.pA1, u ^ 0.9), aF = 178 + (u - 0.5) * 6,
			len = P.Lp * prof, wid = (0.5 + 0.3 * u) * LW, thick = 0.07,
			curl = 26 - 17 * u, cup = 12 + 6 * (1 - u), twist = 3 + 9 * (1 - u),
			z = 0.012 * (np - n), delay = 0.30 + 0.32 * (1 - u), nseg = det.segP, ov = 1.32,
			rachis = det.rachis, corR = corR, transp = 0.03, rip = 3.2 - 1.4 * u, lag = 0.08 + 0.12 * (1 - u),
		}
		sp.cor = corPena("prim", rnd)
		table.insert(voo, sp)
	end

	-- Secundárias (antebraço): mais largas, quase retas, caem para baixo
	local nsec = det.sec
	for n = 1, nsec do
		local v = (n - 1) / math.max(1, nsec - 1) -- 0 = junto do pulso ... 1 = junto do cotovelo
		local len = P.Ls * (0.97 + 0.11 * sin(math.pi * 0.5 * clamp(v / 0.4, 0, 1))
			- 0.27 * clamp((v - 0.4) / 0.6, 0, 1) ^ 1.4)
		local sp = {
			kind = "sec", bone = 2, s = 0.97 - 0.88 * v,
			aA = lerp(P.sA0, P.sA1, v), aF = 178 + (v - 0.5) * 5,
			len = len, wid = (0.8 - 0.1 * v) * LW, thick = 0.07,
			curl = 4 * (1 - v), cup = 8 + 4 * (1 - v), twist = 3,
			z = -0.06 + 0.01 * (nsec - n), delay = 0.12 + 0.25 * (1 - v), nseg = det.segS, ov = 1.3,
			rachis = det.rachis, corR = corR, transp = 0.03, rip = 2.0, lag = 0.04 + 0.08 * (1 - v),
		}
		sp.cor = corPena("sec", rnd)
		table.insert(voo, sp)
	end

	for _, sp in ipairs(voo) do criarPena(w, m, sp) end

	-- Tercárias / escapulares (úmero): curtas, atrás de tudo, fecham a asa junto às costas
	for n = 1, det.terc do
		local v = (n - 1) / math.max(1, det.terc - 1)
		local sp = {
			kind = "terc", bone = 1, s = 0.12 + 0.82 * v, aA = lerp(P.tA0, P.tA1, v), aF = 180,
			len = P.Lt * (0.95 + 0.4 * v), wid = 0.95 * LW, thick = 0.07,
			curl = 0, cup = 8, twist = 2, z = -0.10 + 0.01 * n, delay = 0.05 + 0.05 * n, nseg = det.segS, ov = 1.3,
			transp = 0.03, rip = 1.4, lag = 0.03,
		}
		sp.cor = corPena("terc", rnd)
		criarPena(w, m, sp)
	end

	-- Coberteiras: três fileiras de penas curtas que cobrem a raiz das penas de voo (de baixo para cima)
	local function coberteira(kind, sp0, fl, fw, fz, fd, ja)
		local sp = {
			kind = kind, bone = sp0.bone, s = sp0.s, aA = sp0.aA + rnd:NextNumber(-ja, ja), aF = sp0.aF,
			len = sp0.len * fl * rnd:NextNumber(0.94, 1.06), wid = sp0.wid * fw, thick = 0.055,
			curl = sp0.curl * 0.25, cup = sp0.cup * 0.5, twist = sp0.twist * 0.5, z = sp0.z + fz,
			delay = sp0.delay + fd, dur = 0.7, nseg = 1, ov = 1.15, transp = 0.03,
			rip = sp0.rip * 0.6, lag = sp0.lag,
		}
		sp.cor = corPena(kind, rnd)
		return sp
	end
	for _, sp0 in ipairs(voo) do -- maiores: uma por pena de voo
		criarPena(w, m, coberteira("gc", sp0, 0.46, 1.3, 0.07, 0.07, 2))
	end
	if det.mc then -- médias: entre duas penas de voo vizinhas do mesmo osso
		for idx = 1, #voo - 1 do
			local a, b = voo[idx], voo[idx + 1]
			if a.bone == b.bone then
				local sp = coberteira("mc", a, 0.30, 1.2, 0.14, 0.12, 2)
				sp.s = (a.s + b.s) * 0.5
				sp.aA = (a.aA + b.aA) * 0.5
				sp.len = (a.len + b.len) * 0.5 * 0.30
				criarPena(w, m, sp)
			end
		end
	end
	if det.lc then -- menores: junto à borda de ataque, pequenas e muito brancas
		for _, sp0 in ipairs(voo) do
			local sp = coberteira("lc", sp0, 0.20, 1.0, 0.21, 0.16, 3)
			sp.oy = 0.25
			criarPena(w, m, sp)
		end
	end

	-- Alula (o "polegar"): penas curtas que apontam para cima no pulso
	for n = 1, det.alula do
		local sp = {
			kind = "alula", bone = 3, s = 0.02 + 0.06 * (n - 1), aA = 72 - 16 * (n - 1), aF = 150,
			len = 2.3 - 0.35 * (n - 1), wid = 0.42 * LW, thick = 0.06,
			curl = 10, cup = 0, twist = 0, z = 0.10 + 0.02 * n, delay = 0.55 + 0.05 * n, dur = 0.7, nseg = 1, ov = 1.25,
			transp = 0.06, rip = 2.2, lag = 0.2,
		}
		sp.cor = corPena("alula", rnd)
		criarPena(w, m, sp)
	end

	-- Penugem na raiz: tufos macios e quase redondos sobre o ombro e o úmero
	for n = 1, det.down do
		local osso = (n % 3 == 0) and 2 or 1
		local sp = {
			kind = "down", bone = osso, s = (osso == 1) and rnd:NextNumber(0, 1) or rnd:NextNumber(0, 0.35),
			aA = rnd:NextNumber(150, 215), aF = 180,
			len = rnd:NextNumber(1.5, 2.6), wid = rnd:NextNumber(0.8, 1.25) * LW, thick = 0.34,
			curl = 0, cup = rnd:NextNumber(0, 10), twist = rnd:NextNumber(-12, 12), z = 0.22 + rnd:NextNumber(0, 0.12),
			delay = rnd:NextNumber(0, 0.15), dur = 0.8, nseg = 1, ov = 1.1, transp = 0.14, rip = 1.2, lag = 0.02,
			ox = rnd:NextNumber(-0.5, 0.5), oy = rnd:NextNumber(-0.3, 0.6),
		}
		sp.cor = corPena("down", rnd)
		criarPena(w, m, sp)
	end

	-- Ossos (elipsoides escuros) e "joias" de energia nas articulações
	local corOsso = SOMBRA:Lerp(CONFIG.Cor, 0.25)
	local esp = {0.62, 0.46, 0.34}
	for b = 1, 3 do
		local p = elipsoide(Vector3.new(esp[b], P.L[b], esp[b] * 0.8), corOsso, 0, SP, m)
		w.ossos[b] = {p = p, ip = regParte(p), esp = esp[b], lastKK = -1}
	end
	for b = 1, 2 do
		local p = elipsoide(Vector3.new(0.46, 0.46, 0.46), CONFIG.CorPonta:Lerp(BRANCO, 0.35), 0.2, NEON, m)
		w.orbes[b] = {p = p, ip = regParte(p), lastKK = -1}
	end

	-- Luz e brilho de partículas presos ao osso da mão (acompanham a asa inteira)
	local mao = w.ossos[3].p
	local luz = Instance.new("PointLight")
	luz.Color = CONFIG.Cor:Lerp(BRANCO, 0.25)
	luz.Range = 16 * math.max(w.k, 0.5)
	luz.Brightness = 0
	luz.Shadows = false
	luz.Parent = mao
	w.luz = luz
	table.insert(E.emissoresAsas, emissor(mao, {
		Color = ColorSequence.new(CONFIG.CorPonta:Lerp(BRANCO, 0.4)),
		LightEmission = 0.8,
		Size = seq(0, 0.28 * w.k, 1, 0),
		Transparency = seq(0, 0.2, 1, 1),
		Lifetime = NumberRange.new(1.0, 2.0),
		Speed = NumberRange.new(0.4, 2),
		SpreadAngle = Vector2.new(180, 180),
		Acceleration = Vector3.new(0, 1.2, 0),
	}))

	table.insert(E.asas, w)
	return w
end

-- Mundo = base * raiz * c (direita)  |  espelhado no plano do corpo (esquerda)
local function mundo(lado, base, Pr, PrW, c)
	if lado > 0 then return PrW * c end
	return base * espelhar(Pr * c)
end

-- Posiciona (e, enquanto cresce, redimensiona) cada pena de cada asa. Tudo vai para E.bC e sai num BulkMoveTo.
local function posicionarAsas(t, base, kS)
	local tw = t - T.asas
	local ab = clamp((tw - 1.0) / 0.9, 0, 1) -- fluttering só depois de crescer
	local mov = E.mov
	for _, w in ipairs(E.asas) do
		local k, lado = w.k, w.lado
		local G  = mola(clamp(tw / 1.15, 0, 1)) * kS
		local oH = mola(clamp(tw / 1.0, 0, 1))
		local oF = mola(clamp((tw - 0.10) / 1.0, 0, 1))
		local oM = mola(clamp((tw - 0.22) / 1.0, 0, 1))
		local bat = sin(tw * 1.7 + w.fase) * ab
		local ANG, PX, PY, L = w.ANG, w.PX, w.PY, w.L
		ANG[1] = lerp(w.aF[1], w.aA[1], oH) + bat * 2.2
		ANG[2] = lerp(w.aF[2], w.aA[2], oF) + bat * 3.0
		ANG[3] = lerp(w.aF[3], w.aA[3], oM) + bat * 4.5
		local kk = k * G
		PX[2] = sin(rad(ANG[1])) * L[1] * kk
		PY[2] = cos(rad(ANG[1])) * L[1] * kk
		PX[3] = PX[2] + sin(rad(ANG[2])) * L[2] * kk
		PY[3] = PY[2] + cos(rad(ANG[2])) * L[2] * kk
		PX[4] = PX[3] + sin(rad(ANG[3])) * L[3] * kk
		PY[4] = PY[3] + cos(rad(ANG[3])) * L[3] * kk

		local yaw = w.yaw + rad(9) * mov -- andando, as asas varrem um pouco para trás
		local Pr = CFrame.new(w.ox, w.oy, w.oz) * CFrame.Angles(0, -yaw, 0) * CFrame.Angles(w.pitch + rad(bat * 1.2), 0, 0)
		local PrW = base * Pr

		-- penas
		for _, f in ipairs(w.penas) do
			local g = mola(clamp((tw - f.delay) / f.dur, 0, 1)) * kS
			local sc = k * g
			local b = f.bone
			local bx = PX[b] + (PX[b + 1] - PX[b]) * f.s + f.ox * kk
			local by = PY[b] + (PY[b + 1] - PY[b]) * f.s + f.oy * kk
			local fan = mola(clamp((tw - f.delay * 0.8) / 1.0, 0, 1))
			local rip = 0
			if ab > 0 then rip = sin((tw - f.lag) * 2.4 + w.fase) * f.rip * ab end
			local ang = lerp(f.aF, f.aA, fan) + rip + bat * 2
			local cf = CFrame.new(bx, by, f.z * k) * CFrame.Angles(0, 0, -rad(ang)) * CFrame.Angles(0, rad(f.twist), 0)
			local mudou = abs(sc - f.lastSc) > 5e-4
			local sz = math.max(sc, 0.003)
			if mudou then f.lastSc = sc end
			for j = 1, f.nseg do
				local seg = f.segs[j]
				local cj = f.cu[j]
				cf = cf * CFrame.Angles(-rad(f.cup * cj), 0, rad(f.curl * cj))
				local l = seg.l * sc
				local c = cf * CFrame.new(0, l * 0.5, 0)
				E.bC[seg.ip] = mundo(lado, base, Pr, PrW, c)
				if seg.r then
					E.bC[seg.ir] = mundo(lado, base, Pr, PrW, c * CFrame.new(0, 0, seg.zr * sc))
				end
				if mudou then
					seg.p.Size = seg.s0 * sz
					if seg.r then seg.r.Size = seg.rs0 * sz end
				end
				cf = cf * CFrame.new(0, l, 0)
			end
		end

		-- ossos
		local szk = math.max(kk, 0.003)
		for b = 1, 3 do
			local o = w.ossos[b]
			local c = CFrame.new((PX[b] + PX[b + 1]) * 0.5, (PY[b] + PY[b + 1]) * 0.5, 0.05 * k)
				* CFrame.Angles(0, 0, -rad(ANG[b]))
			E.bC[o.ip] = mundo(lado, base, Pr, PrW, c)
			if abs(kk - o.lastKK) > 5e-4 then
				o.lastKK = kk
				o.p.Size = Vector3.new(o.esp * szk, L[b] * szk * 1.05, o.esp * 0.8 * szk)
			end
		end
		for b = 1, 2 do
			local o = w.orbes[b]
			E.bC[o.ip] = mundo(lado, base, Pr, PrW, CFrame.new(PX[b + 2], PY[b + 2], 0.3 * k))
			if abs(kk - o.lastKK) > 5e-4 then
				o.lastKK = kk
				o.p.Size = Vector3.new(0.46, 0.46, 0.46) * szk
			end
		end

		if w.luz then
			w.luz.Brightness = ((tw < 0) and 0 or (1.1 + 3.4 * math.exp(-tw * 1.6))) * kS
		end
	end
	if tw > 0.9 and not E.emissoresOn then
		E.emissoresOn = true
		for _, pe in ipairs(E.emissoresAsas) do pe.Rate = 8 end
	end
	if #E.bP > 0 then
		workspace:BulkMoveTo(E.bP, E.bC, Enum.BulkMoveMode.FireCFrameChanged)
	end
end

-- ============ AURÉOLA DE ESPADAS ============
local function criarAureola()
	local m = Instance.new("Model")
	m.Name = "Aureola"
	local n = math.max(1, CONFIG.QtdEspadas)
	local K, R = 0.85, 1.3
	local phi = rad(180 - CONFIG.InclinacaoLamina) -- inclinação da vertical, para fora
	local METAL = Enum.Material.Metal
	local lamina = CONFIG.CorEspada
	local couro  = lamina:Lerp(Color3.new(0.05, 0.04, 0.1), 0.75)
	local pontas = {}

	for i = 1, n do
		local a = (i - 1) * (2 * math.pi / n)
		-- Espada: base em y=0, lâmina para +Y; depois inclina para fora (-Z)
		local cfE = CFrame.Angles(0, a, 0) * CFrame.new(0, 0, -R) * CFrame.Angles(-phi, 0, 0)
		local function parte(classe, tam, y, cor, transp, mat, rot)
			local p = novaParte(classe, tam * K, cor, transp, mat, m)
			p.CFrame = cfE * CFrame.new(0, y * K, 0) * (rot or CFrame.new())
			table.insert(E.partsAureola, p)
			return p
		end
		local pomo = parte("Part", Vector3.new(0.3, 0.3, 0.3), 0, lamina, 0.1, NEON)   -- pomo/brilho na base
		pomo.Shape = Enum.PartType.Ball
		parte("Part", Vector3.new(0.17, 0.34, 0.17), 0.28, couro, 0.1, SP)             -- cabo: anel 1
		parte("Part", Vector3.new(0.2, 0.2, 0.2), 0.55, CONFIG.Cor, 0.15, SP)          -- cabo: anel 2
		parte("Part", Vector3.new(0.85, 0.1, 0.14), 0.7, CONFIG.Cor:Lerp(BRANCO, 0.3), 0.1, METAL) -- guarda em cruz
		parte("Part", Vector3.new(0.28, 0.9, 0.07), 1.2, lamina, 0.2, METAL)           -- lâmina 1
		parte("Part", Vector3.new(0.22, 0.9, 0.06), 2.1, lamina, 0.2, METAL)           -- lâmina 2
		-- lâmina 3 (ponta): wedge girado 90° para afinar na largura
		local ponta = parte("WedgePart", Vector3.new(0.05, 0.7, 0.16), 2.9, lamina, 0.25, NEON,
			CFrame.Angles(0, rad(90), 0))
		local att = Instance.new("Attachment")
		att.Position = Vector3.new(0, 0.35 * K, 0)
		att.Parent = ponta
		pontas[i] = att
	end

	-- Aro fino de luz ligando todas as pontas (Beams: 0 parts)
	if n >= 3 then
		for i = 1, n do
			local b = Instance.new("Beam")
			b.Attachment0 = pontas[i]
			b.Attachment1 = pontas[i % n + 1]
			b.Width0, b.Width1 = 0.08, 0.08
			b.FaceCamera = true
			b.LightEmission = 0.6
			b.Color = ColorSequence.new(lamina)
			b.Transparency = NumberSequence.new(0.2)
			b.Segments = 1
			b.Enabled = false
			b.Parent = pontas[i].Parent
			table.insert(E.beams, b)
		end
	end

	m.WorldPivot = CFrame.new() -- pivô na origem: PivotTo move o conjunto rígido
	return m
end

-- ============ CÍRCULO MÁGICO NO CHÃO (SurfaceGui) ============
local function anel(pai, esc, esp, transp)
	local f = Instance.new("Frame")
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Position = UDim2.fromScale(0.5, 0.5)
	f.Size = UDim2.fromScale(esc, esc)
	f.BackgroundTransparency = 1
	f.BorderSizePixel = 0
	f.Parent = pai
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0.5, 0)
	c.Parent = f
	local s = Instance.new("UIStroke")
	s.Color = CONFIG.Cor
	s.Thickness = esp
	s.Transparency = transp
	s.Parent = f
	return s
end

local function barra(pai, cx, cy, comp, esp, rotDeg, transp)
	local f = Instance.new("Frame")
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Position = UDim2.fromScale(cx, cy)
	f.Size = UDim2.fromOffset(comp, esp)
	f.Rotation = rotDeg
	f.BackgroundColor3 = CONFIG.Cor
	f.BackgroundTransparency = transp
	f.BorderSizePixel = 0
	f.Parent = pai
end

local function criarDisco(nome, tam, desenhar)
	local p = novaParte("Part", Vector3.new(tam, 0.05, tam), CONFIG.Cor, 1, SP, workspace) -- direto no workspace
	table.insert(E.fx, p)
	p.Name = nome
	local g = Instance.new("SurfaceGui")
	g.Face = Enum.NormalId.Top
	g.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
	g.CanvasSize = Vector2.new(512, 512)
	g.LightInfluence = 0
	g.Brightness = 1.2
	g.Enabled = false
	desenhar(g)
	g.Parent = p
	return p, g
end

local function desenharExterno(g) -- anel duplo + anel médio + 24 traços radiais
	anel(g, 0.97, 12, 0.1)
	anel(g, 0.90, 4, 0.2)
	anel(g, 0.74, 8, 0.15)
	for i = 0, 23 do
		local ph = rad(i * 15)
		barra(g, 0.5 + 0.41 * cos(ph), 0.5 + 0.41 * sin(ph),
			(i % 2 == 0) and 34 or 22, (i % 3 == 0) and 9 or 4, i * 15, 0.15 + (i % 2) * 0.2)
	end
end

local function desenharInterno(g) -- anel interno + 8 runas de 3 barras em ângulos diferentes
	anel(g, 0.96, 10, 0.1)
	anel(g, 0.82, 3, 0.25)
	anel(g, 0.28, 6, 0.15)
	for i = 0, 7 do
		local ph = rad(i * 45)
		local c = Instance.new("Frame")
		c.AnchorPoint = Vector2.new(0.5, 0.5)
		c.Position = UDim2.fromScale(0.5 + 0.28 * cos(ph), 0.5 + 0.28 * sin(ph))
		c.Size = UDim2.fromOffset(70, 70)
		c.Rotation = i * 45 + 90
		c.BackgroundTransparency = 1
		c.Parent = g
		barra(c, 0.5, 0.5, 52, 6, 90, 0.1)
		barra(c, 0.5, 0.3, 32, 4, 25 + 10 * (i % 3), 0.2)
		barra(c, 0.5, 0.72, 24, 8, -35 + 12 * (i % 4), 0.3)
	end
end

-- Ondas de choque no chão (anéis que expandem e somem)
local function criarOnda(dmax, dur)
	local strokes = {}
	local p, g = criarDisco("Onda", 12, function(gg)
		strokes = {anel(gg, 0.96, 18, 0.05), anel(gg, 0.8, 6, 0.3)}
	end)
	local o = {p = p, g = g, strokes = strokes, t0 = nil, cf = nil, dmax = dmax, dur = dur}
	table.insert(E.ondas, o)
	return o
end

-- ============ SOLO (RAYCAST) ============
local function atualizarSolo()
	local hrp = E.hrp
	local r = workspace:Raycast(hrp.Position, Vector3.new(0, -40, 0), E.rayParams)
	if r then
		E.soloDy = (r.Position + r.Normal * 0.06 - hrp.Position).Y
		E.soloNormal = r.Normal
	else
		E.soloDy = -3
		E.soloNormal = Vector3.yAxis
	end
end

local function cfSolo(pos)
	local n = E.soloNormal
	local dir = E.hrp.CFrame.RightVector
	dir = dir - n * dir:Dot(n)
	if dir.Magnitude < 0.01 then dir = Vector3.xAxis - n * n.X end
	return CFrame.fromMatrix(pos, dir.Unit, n)
end

local function dispararOnda(o, atraso)
	o.cf = cfSolo(E.hrp.Position + Vector3.new(0, E.soloDy + 0.03, 0))
	o.t0 = os.clock() + (atraso or 0)
end

local function atualizarOndas(agora)
	for _, o in ipairs(E.ondas) do
		if o.t0 then
			local a = (agora - o.t0) / o.dur
			if a >= 1 then
				o.t0 = nil
				o.g.Enabled = false
			elseif a >= 0 then
				o.g.Enabled = true
				local d = 3 + o.dmax * EASE.out(a)
				o.p.Size = Vector3.new(d, 0.05, d)
				o.p.CFrame = o.cf
				for _, s in ipairs(o.strokes) do s.Transparency = 0.05 + 0.95 * a end
			end
		end
	end
end

-- ============ PENAS SOLTAS (chuva de penas, 28 partes recicladas) ============
local function criarPenasSoltas()
	E.penas = {}
	for i = 1, 28 do
		local p = elipsoide(Vector3.new(0.3, 1.5, 0.08), CLARO, 0, SP, workspace)
		p.LocalTransparencyModifier = 1
		table.insert(E.fx, p)
		E.penas[i] = {p = p, vivo = false, pos = Vector3.zero, vel = Vector3.zero, t0 = 0, vida = 1,
			ori = CFrame.new(), giro = Vector3.zero, fase = 0}
	end
end

local function soltarPena(pos, vel, vida)
	for _, f in ipairs(E.penas) do
		if not f.vivo then
			f.vivo = true
			f.pos, f.vel, f.vida, f.t0 = pos, vel, vida, os.clock()
			f.ori = CFrame.Angles(math.random() * 6.28, math.random() * 6.28, math.random() * 6.28)
			f.giro = Vector3.new(jit(3), jit(3), jit(4))
			f.fase = math.random() * 6.28
			f.p.Size = Vector3.new(0.3, 1.5, 0.08) * (0.8 + math.random() * 0.7)
			f.p.Transparency = 0
			f.p.LocalTransparencyModifier = 0
			return true
		end
	end
	return false
end

local function atualizarPenas(dt, agora)
	for _, f in ipairs(E.penas) do
		if f.vivo then
			local a = (agora - f.t0) / f.vida
			if a >= 1 then
				f.vivo = false
				f.p.LocalTransparencyModifier = 1
			else
				-- arrasto + gravidade leve + balanço de queda de pena
				f.vel = f.vel * (1 - math.min(1, 1.6 * dt)) + Vector3.new(0, -3.2 * dt, 0)
				local bal = Vector3.new(sin(agora * 3 + f.fase), 0, cos(agora * 2.3 + f.fase)) * 0.9 * dt
				f.pos = f.pos + f.vel * dt + bal
				local d = agora - f.t0
				f.p.CFrame = CFrame.new(f.pos) * f.ori * CFrame.Angles(f.giro.X * d, f.giro.Y * d, f.giro.Z * d)
				f.p.Transparency = (a > 0.7) and ((a - 0.7) / 0.3) or 0
			end
		end
	end
end

-- Lança n penas das asas (posições no referencial do personagem)
local function lancarPenas(n, forca, vidaMin, vidaMax)
	local base = E.hrp.CFrame * CFrame.new(0, E.corpoDy, 0)
	for _ = 1, n do
		local lado = (math.random() < 0.5) and -1 or 1
		local p0 = base:PointToWorldSpace(Vector3.new(lado * (1 + math.random() * 9), 1 + math.random() * 5, 0.9))
		local v = base:VectorToWorldSpace(Vector3.new(lado * (4 + math.random() * 10) * forca,
			(3 + math.random() * 7) * forca, (2 + math.random() * 6) * forca))
		soltarPena(p0, v, vidaMin + math.random() * (vidaMax - vidaMin))
	end
end

-- ============ EFEITOS DA CENA (aura, explosão, luz, câmera) ============
local TEX_FUMACA = "rbxasset://textures/particles/smoke_main.dds"

local function criarEfeitos(char, hrp)
	local function fonte(nome, tam)
		local p = novaParte("Part", tam, CONFIG.Cor, 1, SP, workspace)
		p.Name = nome
		table.insert(E.fx, p)
		return p
	end
	E.fonteCostas = fonte("FonteCostas", Vector3.new(6, 6, 6))
	E.fonteChao   = fonte("FonteChao", Vector3.new(7, 0.2, 7))

	-- Carga: energia nasce numa casca esférica e converge para o centro das costas
	E.peCarga = emissor(E.fonteCostas, {
		Shape = Enum.ParticleEmitterShape.Sphere,
		ShapeInOut = Enum.ParticleEmitterShapeInOut.Inward,
		ShapeStyle = Enum.ParticleEmitterShapeStyle.Surface,
		Speed = NumberRange.new(6, 9),
		Lifetime = NumberRange.new(0.35, 0.5),
		Size = seq(0, 0.4, 1, 0.05),
		Transparency = seq(0, 1, 0.2, 0.1, 1, 0.6),
		Color = ColorSequence.new(CONFIG.Cor, BRANCO),
		LightEmission = 1,
	})
	-- Estouro: faíscas para todo lado
	E.peFaiscas = emissor(E.fonteCostas, {
		Speed = NumberRange.new(28, 60),
		SpreadAngle = Vector2.new(180, 180),
		Lifetime = NumberRange.new(0.6, 1.3),
		Drag = 2.2,
		Size = seq(0, 0.55, 1, 0),
		Transparency = seq(0, 0, 0.7, 0.1, 1, 1),
		Color = ColorSequence.new(BRANCO, CONFIG.Cor),
		LightEmission = 1,
		Acceleration = Vector3.new(0, -6, 0),
	})
	-- Estouro: nuvens de luz que incham (aura) e depois um fiozinho contínuo atrás das costas
	E.peAura = emissor(E.fonteCostas, {
		Texture = TEX_FUMACA,
		Size = seq(0, 5, 1, 18),
		Transparency = seq(0, 0.45, 1, 1),
		Lifetime = NumberRange.new(0.6, 0.9),
		Speed = NumberRange.new(0, 2),
		Rotation = NumberRange.new(0, 360),
		RotSpeed = NumberRange.new(-40, 40),
		SpreadAngle = Vector2.new(180, 180),
		Color = ColorSequence.new(CONFIG.Cor:Lerp(BRANCO, 0.4), CONFIG.Cor),
		LightEmission = 1,
	})
	-- Poeira no chão (carga e estouro)
	E.peChao = emissor(E.fonteChao, {
		Texture = TEX_FUMACA,
		Size = seq(0, 2.5, 1, 7),
		Transparency = seq(0, 0.5, 1, 1),
		Lifetime = NumberRange.new(0.9, 1.5),
		Speed = NumberRange.new(6, 14),
		SpreadAngle = Vector2.new(85, 85),
		Drag = 1.5,
		Rotation = NumberRange.new(0, 360),
		Color = ColorSequence.new(Color3.fromRGB(200, 190, 225)),
		LightEmission = 0.15,
		Acceleration = Vector3.new(0, 2, 0),
	})

	-- Pilar de luz (cilindro vertical) e esfera de choque
	local pilar = novaParte("Part", Vector3.new(38, 6, 6), CONFIG.Cor, 1, NEON, workspace)
	pilar.Shape = Enum.PartType.Cylinder
	pilar.Name = "Pilar"
	table.insert(E.fx, pilar)
	E.pilar = pilar
	local esf = novaParte("Part", Vector3.new(2, 2, 2), CONFIG.Cor:Lerp(BRANCO, 0.3), 1, NEON, workspace)
	esf.Shape = Enum.PartType.Ball
	esf.Name = "Choque"
	table.insert(E.fx, esf)
	E.esfera = esf

	-- Luz no corpo, contorno brilhante (aura) e correção de cor/blur da tela
	local luz = Instance.new("PointLight")
	luz.Color = CONFIG.Cor
	luz.Brightness = 0.4
	luz.Range = 9
	luz.Shadows = false
	luz.Parent = hrp
	table.insert(E.fx, luz)
	E.luz = luz

	pcall(function()
		local h = Instance.new("Highlight")
		h.Adornee = char
		h.FillColor = CONFIG.Cor
		h.OutlineColor = BRANCO
		h.FillTransparency = 1
		h.OutlineTransparency = 1
		h.DepthMode = Enum.HighlightDepthMode.Occluded
		h.Parent = char
		table.insert(E.fx, h)
		E.highlight = h
	end)
	if CONFIG.CameraCinema then
		pcall(function()
			local b = Instance.new("BlurEffect")
			b.Size = 0
			b.Parent = Lighting
			table.insert(E.fx, b)
			local c = Instance.new("ColorCorrectionEffect")
			c.Parent = Lighting
			table.insert(E.fx, c)
			E.blur, E.cc = b, c
		end)
	end

	criarPenasSoltas()
end

-- ============ MOVIMENTO TRAVADO (só durante a pose de poder) ============
local function travar()
	local hum, hrp = E.hum, E.hrp
	E.travado = true
	hum.WalkSpeed = 0
	hum.JumpPower = 0
	hum.JumpHeight = 0
	local v = hrp.AssemblyLinearVelocity
	hrp.AssemblyLinearVelocity = Vector3.new(0, v.Y, 0)
end

local function destravar()
	if not E.travado then return end
	E.travado = false
	local hum = E.hum
	if hum and hum.Parent and E.orig then
		hum.WalkSpeed = (CONFIG.WalkSpeed > 0) and CONFIG.WalkSpeed or E.orig.ws
		hum.JumpPower = E.orig.jp
		hum.JumpHeight = E.orig.jh
	end
end

-- ============ POSE / CENA ============
-- Escreve a Transform convertendo do referencial da peça-pai para o da junta
-- (conjuga pela rotação de C0): funciona em R15, R6 e AnimationConstraint.
local function escrever(j, Tf)
	local cf = j.rcInv * Tf * j.rc
	j.junta.Transform = cf
	j.escrito = cf
end

-- ANIM 1: calcula e escreve a pose (RenderStepped, depois da câmera e do Animator)
local function aplicarPose(t, dt)
	if not E.camada[1] then
		E.corpoDy = 0
		return
	end
	local hrp = E.hrp
	local v = hrp.AssemblyLinearVelocity
	local movendo = Vector3.new(v.X, 0, v.Z).Magnitude > 1
	E.mov += ((movendo and 1 or 0) - E.mov) * math.min(1, dt * 10)

	-- andar quebrado e tremor só entram DEPOIS que a cena termina
	local q = clamp((t - T.fim) / 0.3, 0, 1)
	local mov = E.mov * q

	local crouch = kf(K.crouch, t)
	local agach, estica = math.max(crouch, 0), math.max(-crouch, 0)
	local b, c, el = kf(K.armB, t), kf(K.armC, t), kf(K.elb, t)
	if E.r6 then b = math.min(b * 1.14, 178); c = c * 0.8 end -- R6 não tem cotovelo
	local pitch = rad(kf(K.pitch, t))
	local waist = rad(kf(K.waist, t))
	local rollBase = rad(kf(K.roll, t))
	local trem = (t < T.fim) and kf(K.trem, t) or (0.03 + 0.12 * mov)
	local lev = kf(K.lev, t) -- 0 no chão ... 1 levitando
	local bob = (lev > 0.01) and sin(t * 2.1) * 0.12 * lev or 0

	local function balanco(ph, off)
		return (sin(t * 9 + ph) + 0.5 * sin(t * 15.7 + off) + 0.3 * sin(t * 4.3 + off * 2)) * 0.45 * mov
	end
	local sw = {[1] = balanco(0, 0.4), [-1] = balanco(math.pi, 2.1)}

	for _, j in ipairs(E.juntas) do
		local p, lado = j.papel, j.lado
		local Tf
		if p == "ombro" then
			Tf = CFrame.Angles(0, 0, lado * rad(c)) * CFrame.Angles(rad(b), 0, 0)
				* CFrame.Angles(jit(trem * 0.5), 0, jit(trem * 0.5))
		elseif p == "cotovelo" then
			Tf = CFrame.Angles(rad(el) + jit(trem * 0.5), 0, 0)
		elseif p == "quadril" then
			local ang = (E.r6 and rad(18) or rad(35)) * agach + sw[lado] + jit(trem) - lev * rad(8)
			Tf = CFrame.Angles(0, 0, lado * rad(9) * agach) * CFrame.Angles(ang, 0, 0) -- pernas abertas na carga
		elseif p == "joelho" then
			local kn = rad(70) * agach + math.max(0, -sw[lado]) * 1.1 + math.abs(jit(trem * 0.5)) + lev * rad(24)
			Tf = CFrame.Angles(-kn, 0, 0)
		elseif p == "pescoco" then
			local roll = rollBase + sin(t * 3.1) * rad(10) * (0.6 + mov) * q + jit(trem * 0.5)
			local yaw = sin(t * 1.7) * rad(8) * q + jit(trem * 0.4)
			Tf = CFrame.Angles(pitch + jit(trem * 0.3), yaw, roll)
		elseif p == "cintura" then
			Tf = CFrame.Angles(waist + sin(t * 2.3) * rad(3) * q, 0, jit(trem * 0.2))
		elseif p == "raiz" then
			-- agacha na carga, estica no pico, depois levita; E.corpoDy diz às asas/auréola onde o tronco está
			local dy = (E.r6 and 0 or 0.36) * agach - 0.25 * estica - lev * 0.85 - bob
			E.corpoDy = -dy
			Tf = CFrame.new(0, -dy, 0)
		elseif p == "neutro" then
			Tf = CFrame.new() -- pulsos e tornozelos
		end
		if Tf then escrever(j, Tf) end
	end
end

-- ANIM 1 (reforço): reaplica os últimos valores escritos antes da física (RunService.Stepped)
local function reaplicarInterno()
	if not (E.ativo and E.camada[1]) then return end
	for _, j in ipairs(E.juntas) do
		local cf = j.escrito
		if cf then j.junta.Transform = cf end
	end
end
local function reaplicarPose()
	pcall(reaplicarInterno)
end

-- ============ CÂMERA ============
local function camera(t, agora, kS)
	if not CONFIG.CameraCinema then return end
	local cam = workspace.CurrentCamera
	if not cam then return end
	local pos = t - T.pico

	-- FOV: aperta devagar na carga, soco no estouro, volta ao normal
	if E.fovBase and t < T.pico + 2.4 then
		local d
		if pos < 0 then
			d = -6 * EASE.sine(clamp(t / T.pico, 0, 1))
		else
			d = -6 * math.exp(-pos * 18) + 14 * (1 - math.exp(-pos * 18)) * math.exp(-pos * 2.2)
		end
		cam.FieldOfView = E.fovBase + d * kS
		E.fovTocado = true
	elseif E.fovTocado then
		E.fovTocado = false
		cam.FieldOfView = E.fovBase
	end

	-- tremor: ronco crescente na carga + sacudida no estouro
	local k = 0
	if pos < 0 then
		k = 0.05 * (t / T.pico) ^ 2
	elseif E.shakeT0 then
		local a = (agora - E.shakeT0) / 0.7
		if a >= 1 then E.shakeT0 = nil else k = (1 - a) ^ 1.5 * 0.55 end
	end
	if k > 0 then
		cam.CFrame = cam.CFrame * CFrame.new(jit(k), jit(k), 0) * CFrame.Angles(0, 0, jit(k * 0.03))
	end
end

-- ============ EVENTOS DA CENA ============
local function estouro()
	flash(0.12, 0.65)
	setVis(E.partsAsas, true)
	for _, g in ipairs(E.gCirculo) do g.Enabled = true end
	dispararOnda(E.ondas[1], 0)
	if E.ondas[2] then dispararOnda(E.ondas[2], 0.18) end
	E.shakeT0 = os.clock()
	if E.peFaiscas then E.peFaiscas:Emit(80) end
	if E.peAura then E.peAura:Emit(9) end
	if E.peChao then E.peChao:Emit(30) end
	lancarPenas(22, 1, 2.2, 3.6)
	tocar(CONFIG.SoundId, 1, 1)
end

local function aureolaSobe()
	setVis(E.partsAureola, true)
	for _, b in ipairs(E.beams) do b.Enabled = true end
end

-- ============ POSICIONAMENTO ============
local function posicionar(t, kS)
	local hrp = E.hrp
	local base = hrp.CFrame * CFrame.new(0, E.corpoDy, 0)

	posicionarAsas(t, base, kS)

	-- Auréola: sobe de 1 para 4.1 studs depois que as asas estão abertas
	local sobe = EASE.out(clamp((t - T.aureola) / 0.5, 0, 1))
	local h = 1 + 3.1 * sobe + ((t > T.aureola + 0.5) and sin(t * 2) * 0.12 or 0)
	E.aureola:PivotTo(CFrame.new(hrp.Position + Vector3.new(0, h + E.corpoDy * 0.7, 0)) * CFrame.Angles(0, t * 0.5, 0))

	-- Círculo: nasce na carga e cresce até o estouro; o anel externo gira para um lado, o interno para o outro
	local cs = cfSolo(hrp.Position + Vector3.new(0, E.soloDy, 0))
	local esc = (0.15 + 0.85 * EASE.out(clamp((t - 0.1) / 1.7, 0, 1))) * kS
	local d1, d2 = math.max(14 * esc, 0.05), math.max(9.6 * esc, 0.05)
	E.discoExt.Size = Vector3.new(d1, 0.05, d1)
	E.discoExt.CFrame = cs * CFrame.Angles(0, t * 0.8, 0)
	E.discoInt.Size = Vector3.new(d2, 0.05, d2)
	E.discoInt.CFrame = cs * CFrame.new(0, 0.02, 0) * CFrame.Angles(0, -t * 1.1, 0)
end

-- ============ EFEITOS POR FRAME ============
local function atualizarEfeitos(t, dt, kS, agora)
	local hrp = E.hrp
	local carga = clamp(t / T.pico, 0, 1)
	local pos = t - T.pico
	local flashK = (pos > 0) and math.exp(-pos * 5) or 0
	local base = hrp.CFrame * CFrame.new(0, E.corpoDy, 0)

	E.fonteCostas.CFrame = base * CFrame.new(0, 1.3, 1.0)
	local chao = hrp.Position + Vector3.new(0, E.soloDy, 0)
	E.fonteChao.CFrame = cfSolo(chao + Vector3.new(0, 0.1, 0))

	-- partículas contínuas
	if pos < 0 then
		E.peCarga.Rate = (12 + 150 * carga * carga) * kS
		E.peChao.Rate = 16 * carga * kS
	else
		E.peCarga.Rate = 0
		E.peChao.Rate = (pos < 0.6) and 24 or 0
		E.peAura.Rate = (pos > 0.2) and 4 * kS or 0
	end

	-- luz do corpo e contorno
	local b = (pos < 0) and (0.4 + 1.8 * carga * carga) or (0.7 + 5 * math.exp(-pos * 3))
	E.luz.Brightness = b * kS
	E.luz.Range = 9 + ((pos < 0) and 6 * carga or 14 * math.exp(-pos * 2))
	if E.highlight then
		local g = ((pos < 0) and (carga * carga * 0.55) or (0.14 + 0.8 * math.exp(-pos * 2.5))) * kS
		E.highlight.FillTransparency = 1 - g * 0.75
		E.highlight.OutlineTransparency = 1 - math.min(1, g * 1.6)
	end

	-- pilar de luz: fino e quase invisível na carga, explode no estouro e some devagar
	local tr, d
	if pos < 0 then
		tr = 0.96 - 0.1 * carga * carga
		d = 4 + 1.5 * carga
	else
		tr = 0.35 + 0.65 * ss(0, 1.5, pos)
		d = 5.5 + 5 * EASE.out(clamp(pos / 0.4, 0, 1))
	end
	E.pilar.Transparency = clamp(tr + (1 - kS), 0, 1)
	E.pilar.Size = Vector3.new(38, d, d)
	E.pilar.CFrame = cfSolo(chao) * CFrame.new(0, 19, 0) * CFrame.Angles(0, 0, math.pi / 2)

	-- esfera de choque saindo das costas
	if pos >= 0 and pos < 0.55 then
		local a = pos / 0.55
		local dd = 2 + 40 * EASE.out(a)
		E.esfera.Size = Vector3.new(dd, dd, dd)
		E.esfera.CFrame = CFrame.new(E.fonteCostas.Position)
		E.esfera.Transparency = 0.1 + 0.9 * a
	else
		E.esfera.Transparency = 1
	end

	-- blur e tint da tela
	if E.blur and E.cc then
		local bl, br, ct, tint
		if pos < 0 then
			bl, br, ct, tint = 3 * carga ^ 3, 0, 0.08 * carga * carga, 0.25 * carga * carga
		else
			bl, br = 20 * math.exp(-pos * 6), 0.14 * flashK
			ct, tint = 0.14 * flashK + 0.04 * math.exp(-pos), 0.3 * math.exp(-pos * 1.5)
		end
		E.blur.Size = bl * kS
		E.cc.Brightness = br * kS
		E.cc.Contrast = ct * kS
		E.cc.TintColor = BRANCO:Lerp(CONFIG.Cor, tint * kS)
	end

	-- depois da cena, uma pena solta de vez em quando
	if E.fFim and kS > 0.99 then
		E.goteira -= dt
		if E.goteira <= 0 then
			E.goteira = 0.45 + math.random() * 0.4
			lancarPenas(1, 0.25, 3.5, 5)
		end
	end

	atualizarOndas(agora)
	atualizarPenas(dt, agora)
end

-- ============ REVERSÃO / LIMPEZA ============
-- limpar: desfaz tudo na hora (usado em morte, respawn, erro e no fim da animação de saída)
local function limpar(msg, comFlash)
	if not E.ativo then return end
	E.ativo = false
	E.saida = nil

	pcall(function() RunService:UnbindFromRenderStep(NOME_POSE) end)
	for _, c in ipairs(E.conexoes) do pcall(function() c:Disconnect() end) end
	E.conexoes = {}

	-- Destrói tudo que foi criado (models, parts soltas, emissores, luz, efeitos de tela)
	for _, o in ipairs(E.fx) do pcall(function() o:Destroy() end) end
	E.fx = {}

	for _, j in ipairs(E.juntas) do -- restaura TODOS os Transform
		pcall(function() j.junta.Transform = CFrame.new() end)
	end
	-- devolve Animators e Animate ao estado de antes
	for _, a in ipairs(E.animators) do
		local pai = E.animOff[a]
		if pai and pai.Parent then pcall(function() a.Parent = pai end) end
	end
	if E.animate then pcall(function() E.animate.Enabled = E.animateOrig end) end

	local hum = E.hum
	if hum and hum.Parent and E.orig then
		pcall(function()
			hum.WalkSpeed = E.orig.ws
			hum.JumpPower = E.orig.jp
			hum.JumpHeight = E.orig.jh
		end)
	end
	if E.fovTocado and E.fovBase then
		local cam = workspace.CurrentCamera
		if cam then pcall(function() cam.FieldOfView = E.fovBase end) end
	end

	E.travado, E.fovTocado, E.shakeT0 = false, false, nil
	E.luz, E.highlight, E.blur, E.cc = nil, nil, nil, nil
	E.pilar, E.esfera, E.fonteCostas, E.fonteChao = nil, nil, nil, nil
	E.peCarga, E.peFaiscas, E.peAura, E.peChao = nil, nil, nil, nil
	E.asas, E.aureola, E.discoExt, E.discoInt, E.ondas = {}, nil, nil, nil, {}
	E.partsAsas, E.partsAureola, E.beams, E.bP, E.bC = {}, {}, {}, {}, {}
	E.gCirculo, E.emissoresAsas, E.penas = {}, {}, {}
	E.juntas, E.animators, E.animOff, E.animate = {}, {}, {}, nil
	E.char, E.hum, E.hrp = nil, nil, nil

	atualizarBotao()
	if comFlash then flash(0.4, 0.3) end
	if msg and msg ~= "" then setStatus(msg, nil, 2.5) else setStatus("") end
end

-- reverter: com `animado`, as asas encolhem (0.7 s) antes de tudo ser removido
local function reverter(msg, comFlash, animado)
	if not E.ativo then return end
	if animado and not E.saida then
		E.saida = {t0 = os.clock(), dur = 0.7, msg = msg}
		destravar()
		setVis(E.partsAureola, false)
		for _, b in ipairs(E.beams) do b.Enabled = false end
		for _, g in ipairs(E.gCirculo) do g.Enabled = false end
		for _, o in ipairs(E.ondas) do
			o.t0 = nil
			o.g.Enabled = false
		end
		atualizarBotao()
		setStatus("revertendo...")
		return
	end
	limpar(msg, comFlash)
end

-- ============ LOOP PRINCIPAL (BindToRenderStep acima da câmera) ============
local function passo(dt)
	if not (E.char and E.char.Parent and E.hum and E.hum.Parent and E.hrp and E.hrp.Parent) then
		limpar("personagem removido", false)
		return
	end
	local agora = os.clock()
	local t = agora - E.t0
	E.t = t
	E.frame += 1

	local kS = 1
	if E.saida then
		local a = (agora - E.saida.t0) / E.saida.dur
		if a >= 1 then
			limpar(E.saida.msg, true)
			return
		end
		kS = (1 - a) ^ 2 -- encolhe rápido no começo
	end
	E.kS = kS

	-- linha do tempo da cena (cada evento dispara uma vez, na ordem)
	if t >= T.pico and not E.fEstouro then
		E.fEstouro = true
		if not E.saida then estouro() end
	end
	if t >= T.aureola and not E.fAureola then
		E.fAureola = true
		if not E.saida then aureolaSobe() end
	end
	if t >= T.destrava and not E.fDestrava then
		E.fDestrava = true
		destravar()
	end
	if t >= T.fim and not E.fFim then
		E.fFim = true
		if not E.saida then setStatus(textoPadrao()) end
	end

	if E.travado then -- mantém travado mesmo que o jogo mexa na velocidade
		local hum = E.hum
		hum.WalkSpeed = 0
		hum.JumpPower = 0
		hum.JumpHeight = 0
	end

	if E.frame % 3 == 0 then atualizarSolo() end -- raycast a cada 3 frames
	if E.frame % 30 == 0 then aplicarCamadas() end -- reafirma Animate/Animators
	if E.camada[2] then -- ANIM 2: silencia o que estiver tocando
		for _, a in ipairs(E.animators) do silenciar(a) end
	end
	if #E.juntas > 0 then aplicarPose(t, dt) end -- ANIM 1
	posicionar(t, kS)
	atualizarEfeitos(t, dt, kS, agora)
	camera(t, agora, kS)
end

local function aoRenderizar(dt)
	if not E.ativo then return end
	local ok, err = pcall(passo, dt)
	if not ok then
		E.erros += 1
		if not E.primeiroErro then
			E.primeiroErro = tostring(err)
			warn("[Forma] " .. E.primeiroErro)
			setStatus("Erro: " .. E.primeiroErro, VERMELHO)
		elseif E.erros % 60 == 0 then
			setStatus(("Erros: %d | primeiro: %s"):format(E.erros, E.primeiroErro), VERMELHO)
		end
		if E.erros >= 300 then limpar("muitos erros, forma revertida", false) end
	end
end

-- ============ CONSTRUÇÃO / ATIVAÇÃO ============
local function construir(char, hum, hrp)
	E.ativo = true
	E.saida = nil
	E.char, E.hum, E.hrp = char, hum, hrp
	E.r6 = hum.RigType == Enum.HumanoidRigType.R6
	E.erros, E.primeiroErro, E.frame, E.mov, E.t, E.corpoDy, E.kS = 0, nil, 0, 0, 0, 0, 1
	E.fEstouro, E.fAureola, E.fDestrava, E.fFim = false, false, false, false
	E.nParts, E.emissoresOn, E.goteira, E.shakeT0, E.fovTocado = 0, false, 0, nil, false
	E.camada = {true, true, true}
	E.partsAsas, E.partsAureola, E.beams, E.bP, E.bC = {}, {}, {}, {}, {}
	E.gCirculo, E.ondas, E.animOff, E.animators, E.animate = {}, {}, {}, {}, nil
	E.emissoresAsas, E.penas, E.asas, E.juntas, E.conexoes, E.fx = {}, {}, {}, {}, {}, {}
	E.orig = {ws = hum.WalkSpeed, jp = hum.JumpPower, jh = hum.JumpHeight}

	local cam = workspace.CurrentCamera
	E.fovBase = cam and cam.FieldOfView or nil

	-- Raycast do círculo: exclui o personagem (as parts de efeito têm CanQuery=false)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = {char}
	rp.IgnoreWater = true
	E.rayParams = rp

	-- Procura juntas (Motor6D ou AnimationConstraint) e todos os Animators
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("Motor6D") or d:IsA("AnimationConstraint") then
			local info = MAPA[d.Name]
			if info then
				local c0 = d.C0
				local rc = c0 - c0.Position
				table.insert(E.juntas, {junta = d, papel = info[1], lado = info[2], rc = rc, rcInv = rc:Inverse()})
			end
		elseif d:IsA("Animator") then
			registrarAnimator(d)
		end
	end
	local animate = char:FindFirstChild("Animate")
	if animate and animate:IsA("LocalScript") then
		E.animate = animate
		E.animateOrig = animate.Enabled
	end
	if #E.juntas == 0 then
		E.camada = {false, false, false}
		warn("[Forma] Nenhuma junta encontrada; animações mantidas.")
		setStatus("Nenhuma junta encontrada: pose desativada, animações mantidas", VERMELHO, 4)
	end

	-- Constrói tudo, parenta e posiciona NO MESMO FRAME (nada fica na origem)
	for i = 1, clamp(CONFIG.QtdAsas, 0, 8) do criarAsa(i) end
	E.aureola = criarAureola()
	E.aureola.Parent = workspace
	table.insert(E.fx, E.aureola)

	E.discoExt = criarDisco("CirculoExterno", 14, desenharExterno)
	E.discoInt = criarDisco("CirculoInterno", 9.6, desenharInterno)
	E.gCirculo = {E.discoExt:FindFirstChildOfClass("SurfaceGui"), E.discoInt:FindFirstChildOfClass("SurfaceGui")}
	criarOnda(30, 0.6)
	criarOnda(46, 0.9)
	criarEfeitos(char, hrp)

	E.t0 = os.clock()
	atualizarSolo()
	if #E.juntas > 0 then aplicarPose(0, 1 / 60) end -- já posado antes do 1º frame
	posicionar(0, 1)
	atualizarEfeitos(0, 1 / 60, 1, E.t0)

	-- Asas e auréola ficam ocultas até o estouro / a subida; o círculo já aparece na carga
	setVis(E.partsAsas, false)
	setVis(E.partsAureola, false)
	for _, g in ipairs(E.gCirculo) do g.Enabled = true end
	print(("[Forma] partes de efeito: %d (asas: %d)"):format(E.nParts, #E.bP))

	-- Movimento: trava na pose de poder (destrava em T.destrava) ou só ajusta a velocidade
	if CONFIG.TravaMovimento then
		travar()
	elseif CONFIG.WalkSpeed > 0 then
		hum.WalkSpeed = CONFIG.WalkSpeed
	end

	tocar(CONFIG.SomCarga ~= "" and CONFIG.SomCarga or CONFIG.SoundId, 0.7, 0.5)
	aplicarCamadas() -- liga ANIM 2 e 3 (a 1 é o próprio loop abaixo)

	RunService:BindToRenderStep(NOME_POSE, Enum.RenderPriority.Camera.Value + 10, aoRenderizar)
	table.insert(E.conexoes, RunService.Stepped:Connect(reaplicarPose))
	table.insert(E.conexoes, hum.Died:Connect(function()
		limpar("revertido (morreu)", false)
	end))
	table.insert(E.conexoes, char.DescendantAdded:Connect(function(d)
		if d:IsA("Animator") then
			registrarAnimator(d)
			task.defer(aplicarCamadas)
		end
	end))

	atualizarBotao()
	setStatus(textoPadrao())
end

local function ativar()
	local char = player.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (char and char.Parent and hum and hrp) or hum.Health <= 0 then
		setStatus("personagem não carregado", VERMELHO, 2.5)
		return
	end
	setStatus("ativando...")
	local ok, err = pcall(construir, char, hum, hrp)
	if not ok then
		limpar("", false)
		setStatus("Erro ao ativar: " .. tostring(err), VERMELHO, 6)
		warn("[Forma] " .. tostring(err))
	end
end

local function alternar()
	if E.saida then return end
	if E.ativo then reverter("revertido", true, true) else ativar() end
end

-- ============ ENTRADAS ============
table.insert(globais, botao.Activated:Connect(alternar)) -- toque e mouse
for i = 1, 3 do
	table.insert(globais, chips[i].Activated:Connect(function()
		if E.ativo and not E.saida then definirCamada(i, not E.camada[i]) end
	end))
end
table.insert(globais, UIS.InputBegan:Connect(function(input, gpe)
	if gpe or UIS:GetFocusedTextBox() then return end
	if input.KeyCode == Enum.KeyCode.F then alternar() end
end))
-- Limpa quando o personagem é removido (respawn/reset)
table.insert(globais, player.CharacterRemoving:Connect(function(c)
	if E.ativo and E.char == c then limpar("", false) end
end))

if COMP then
	COMP.__FormaV4_limpar = function()
		pcall(limpar, "", false)
		for _, c in ipairs(globais) do pcall(function() c:Disconnect() end) end
		pcall(function() gui:Destroy() end)
	end
end

atualizarBotao()
