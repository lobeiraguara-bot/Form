--[[
  FORMA TRANSFORMADA v3 — LocalScript (funciona em qualquer container do cliente)
  Tudo é construído por código (GUI, efeitos, pose, cena). Sem pasta no workspace:
  as parts/models ficam soltos no workspace e são rastreados na lista E.fx.

  ORÇAMENTO DE PARTS (aprox. 300):
   * Asas: geometria procedural em camadas, com primárias, secundárias,
     coberturas e penugem individualizadas.
   * Espadas: 7 parts x10 = 70 (pomo/brilho, 2 anéis de cabo, guarda,
     3 seções de lâmina). O aro de luz entre as pontas usa Beams (0 parts).
   * Círculo (2 discos) + onda de choque = 3 parts, desenhados em SurfaceGui.

  ANIMAÇÃO: três estratégias independentes e alternáveis. Método 1 suspende
  Animate; método 2 neutraliza tracks; método 3 isola Animator. O vigia
  detecta sobrescrita sem acumular os efeitos dos métodos anteriores.
  O toast mostra o método ativo; o botão "MÉTODO ›" troca à mão para testar.
]]

-- ============ CONFIGURAÇÃO ============
local CONFIG = {
	Cor        = Color3.fromRGB(170, 120, 255), -- círculo, luz e partículas
	CorAsa     = Color3.fromRGB(235, 235, 255),
	CorEspada  = Color3.fromRGB(200, 220, 255),
	QtdEspadas = 10,
	QtdAsas    = 4,     -- duas camadas por lado, formando asas largas
	WalkSpeed  = 18,    -- <= 0 mantém o original
	SoundId    = "",    -- impacto, ex.: "rbxassetid://123"; vazio = sem som
	SomCarga   = "",    -- opcional; vazio = reusa SoundId grave (PlaybackSpeed 0.5)

	InclinacaoLamina = 148, -- graus a partir do eixo "para baixo" (148 => 32° da vertical)
	QtdSecundarias   = 10,
	QtdCoberturas    = 14,
	QtdPrimarias     = 12,
	QtdPenugem       = 12,
	LarguraPena      = 1.35, -- multiplicador da largura das penas
	DuracaoCrescimento = 1.25,
	DuracaoPose = 1.5
}

-- ============ SERVIÇOS ============
local Players      = game:GetService("Players")
local RunService   = game:GetService("RunService")
local UIS          = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Debris       = game:GetService("Debris")

local player = Players.LocalPlayer
local rad, sin, cos, clamp = math.rad, math.sin, math.cos, math.clamp

local NOME_POSE  = "FormaPose"
local NOME_VIGIA = "FormaVigia"
local METODOS = {"BindToRenderStep", "parando tracks do Animator", "Animator desligado"}
local VERMELHO = Color3.fromRGB(255, 110, 110)
local AMARELO  = Color3.fromRGB(255, 220, 110)
local BRANCO   = Color3.new(1, 1, 1)

-- ============ ESTADO ============
local E = {
	ativo = false, char = nil, hum = nil, hrp = nil, r6 = false,
	fx = {}, rayParams = nil, conexoes = {},
	juntas = {}, animate = nil, walkOrig = nil,
	animators = {}, animOff = {}, minhasTracks = {}, animateOriginal = nil,
	walkOrig = nil, jumpOrig = nil, autoRotateOrig = nil,
	luz = nil, particulas = nil,
	asas = {}, aureola = nil, discoExt = nil, discoInt = nil, onda = nil,
	gCirculo = {}, gOnda = nil, ondaStrokes = {},
	partsAsas = {}, partsAureola = {}, beams = {}, bP = {}, bC = {},
	soloDy = -3, soloNormal = Vector3.yAxis,
	erros = 0, primeiroErro = nil, frame = 0, mov = 0, t0 = 0, t = 0,
	f1 = false, f2 = false, f3 = false,
	ondaT0 = nil, ondaCF = nil, shakeT0 = nil,
	metodo = 1, grace = 0, ruinsSeq = 0, avisou = false, nParts = 0,
	poseOriginais = {}, movimentoRestaurado = false,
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
}

-- ============ UTILIDADES ============
local function jit(a) return (math.random() - 0.5) * 2 * a end

local EASE = {
	lin  = function(x) return x end,
	sine = function(x) return 0.5 - 0.5 * cos(math.pi * x) end,
	out  = function(x) return 1 - (1 - x) ^ 3 end,
	["in"] = function(x) return x * x end,
}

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

-- Canais da cena (tempos em s; ângulos em graus)
-- carga 0-0.7 | estouro 0.7-1.1 | assentamento 1.1-1.5
local K_CROUCH = {{0, 0}, {0.7, 1, "sine"}, {0.9, -0.5, "out"}, {1.5, 0, "sine"}}
local K_ARMB   = {{0, 0}, {0.7, 0, "sine"}, {0.95, 175, "out"}, {1.1, 175, "lin"}, {1.5, 140, "sine"}}
local K_ARMC   = {{0, 6}, {0.7, 6, "lin"}, {0.95, -12, "out"}, {1.1, -12, "lin"}, {1.5, 25, "sine"}}
local K_ELB    = {{0, 8}, {0.7, 14, "sine"}, {0.95, 0, "out"}, {1.1, 0, "lin"}, {1.5, 80, "sine"}}
local K_PITCH  = {{0, 0}, {0.7, -22, "sine"}, {0.95, 20, "out"}, {1.1, 18, "lin"}, {1.5, 6, "sine"}}
local K_WAIST  = {{0, 0}, {0.7, -14, "sine"}, {0.95, 16, "out"}, {1.1, 16, "lin"}, {1.5, 0, "sine"}}
local K_ROLL   = {{0, 0}, {1.1, 0, "lin"}, {1.5, 18, "sine"}}
local K_TREM   = {{0, 0.02}, {0.7, 0.15, "in"}, {0.95, 0.04, "out"}, {1.5, 0.03, "sine"}}

-- Espelha um CFrame no eixo X
local function espelhar(cf)
	local x, y, z, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cf:GetComponents()
	return CFrame.new(-x, y, z, r00, -r01, -r02, -r10, r11, r12, -r20, r21, r22)
end

-- ============ INTERFACE ============
local pgui = player:WaitForChild("PlayerGui")

-- Se o script rodar de novo (respawn em StarterCharacterScripts), remove a GUI antiga
local antiga = pgui:FindFirstChild("FormaGui")
if antiga then antiga:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "FormaGui"
gui.IgnoreGuiInset = true
gui.ResetOnSpawn = false
gui.Enabled = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.DisplayOrder = 9999 -- fica acima de qualquer GUI do jogo
gui.Parent = pgui
print("[Forma] GUI criada em", gui:GetFullName())

-- Vigia da GUI: se o jogo apagar, desabilitar ou mover, ela volta sozinha
task.spawn(function()
	while gui do
		task.wait(1)
		if gui.Parent ~= pgui then gui.Parent = pgui end
		if not gui.Enabled then gui.Enabled = true end
	end
end)

local flashFrame = Instance.new("Frame")
flashFrame.Size = UDim2.fromScale(1, 1)
flashFrame.BackgroundColor3 = BRANCO
flashFrame.BackgroundTransparency = 1
flashFrame.BorderSizePixel = 0
flashFrame.Active = false
flashFrame.ZIndex = 100
flashFrame.Parent = gui

local botao = Instance.new("TextButton")
botao.Size = UDim2.fromOffset(260, 70)
botao.AnchorPoint = Vector2.new(0.5, 1)
botao.Position = UDim2.new(0.5, 0, 1, -30)
botao.BackgroundColor3 = Color3.fromRGB(90, 50, 200)
botao.TextColor3 = BRANCO
botao.Font = Enum.Font.GothamBold
botao.TextSize = 26
botao.Text = "TRANSFORMAR"
botao.ZIndex = 10
botao.Visible = true
botao.AutoButtonColor = true
botao.Parent = gui
Instance.new("UICorner", botao).CornerRadius = UDim.new(0, 14)
local stroke = Instance.new("UIStroke", botao)
stroke.Color = BRANCO
stroke.Thickness = 2

local statusLabel = Instance.new("TextLabel")
statusLabel.Size = UDim2.fromOffset(460, 44)
statusLabel.AnchorPoint = Vector2.new(0.5, 1)
statusLabel.Position = UDim2.new(0.5, 0, 1, -108)
statusLabel.BackgroundTransparency = 1
statusLabel.Font = Enum.Font.GothamMedium
statusLabel.TextSize = 18
statusLabel.TextColor3 = BRANCO
statusLabel.TextStrokeTransparency = 0.4
statusLabel.TextWrapped = true
statusLabel.Text = ""
statusLabel.ZIndex = 10
statusLabel.Parent = gui

local botaoMetodo = Instance.new("TextButton")
botaoMetodo.Size = UDim2.fromOffset(170, 30)
botaoMetodo.AnchorPoint = Vector2.new(0.5, 1)
botaoMetodo.Position = UDim2.new(0.5, 0, 1, -170)
botaoMetodo.BackgroundColor3 = Color3.fromRGB(40, 40, 60)
botaoMetodo.BackgroundTransparency = 0.2
botaoMetodo.TextColor3 = BRANCO
botaoMetodo.Font = Enum.Font.GothamMedium
botaoMetodo.TextSize = 16
botaoMetodo.Text = "MÉTODO ›"
botaoMetodo.Visible = false
botaoMetodo.ZIndex = 10
botaoMetodo.Parent = gui
Instance.new("UICorner", botaoMetodo).CornerRadius = UDim.new(0, 8)

-- Texto padrão do toast (inclui o método de animação em uso)
local function textoPadrao()
	if not E.ativo then return "" end
	local base = E.f3 and "forma ativa" or "ativando..."
	return base .. " | método " .. E.metodo .. ": " .. METODOS[E.metodo]
end

local statusToken = 0
local function setStatus(txt, cor, dur)
	statusToken += 1
	local tk = statusToken
	statusLabel.Text = txt
	statusLabel.TextColor3 = cor or BRANCO
	if dur then
		task.delay(dur, function()
			if tk == statusToken then
				statusLabel.Text = textoPadrao()
				statusLabel.TextColor3 = BRANCO
			end
		end)
	end
end

local function atualizarBotao()
	botao.Text = E.ativo and "REVERTER" or "TRANSFORMAR"
	botao.BackgroundColor3 = E.ativo and Color3.fromRGB(190, 50, 70) or Color3.fromRGB(90, 50, 200)
	botaoMetodo.Visible = E.ativo
end

local function flash(transp, dur)
	flashFrame.BackgroundTransparency = transp
	TweenService:Create(flashFrame, TweenInfo.new(dur), {BackgroundTransparency = 1}):Play()
end

-- ============ ANIMATOR: métodos 2 e 3 ============
local function pararTracks() -- método 2
	for _, an in ipairs(E.animators) do
		if an.Parent then
			for _, tr in ipairs(an:GetPlayingAnimationTracks()) do
				if not E.minhasTracks[tr] then -- "exceto as nossas" (não temos nenhuma)
					tr:AdjustWeight(0, 0.1)
					tr:Stop(0.1)
				end
			end
		end
	end
end

local function desligarAnimators() -- método 3
	for _, an in ipairs(E.animators) do
		local ja = false
		for _, r in ipairs(E.animOff) do if r.an == an then ja = true end end
		if not ja and an.Parent then
			-- Isola o Animator sem destruir a instância; o pai original é restaurado ao sair.
			table.insert(E.animOff, {an = an, modo = "parent", pai = an.Parent})
			an.Parent = nil
		end
	end
end

local function ligarAnimators()
	for _, r in ipairs(E.animOff) do
		if r.modo == "enabled" then
			pcall(function() r.an.Enabled = true end)
		elseif r.pai and r.pai.Parent then
			pcall(function() r.an.Parent = r.pai end)
		end
	end
	E.animOff = {}
end

local function restaurarModoAnimacao()
	ligarAnimators()
	if E.animate and E.animate.Parent and E.animateOriginal ~= nil then
		pcall(function() E.animate.Enabled = E.animateOriginal end)
	end
end

local function definirMetodo(m, aviso)
	-- Cada método começa de um estado limpo: nenhum método herda o anterior.
	restaurarModoAnimacao()
	E.metodo = m
	E.ruinsSeq = 0
	E.grace = 20

	if E.animate and E.animate.Parent then
		if m == 1 then
			-- Método 1: o loop de render controla a pose; Animate fica suspenso.
			E.animate.Enabled = false
		elseif m == 2 then
			-- Método 2: Animate continua ativo; as tracks são neutralizadas no loop.
			E.animate.Enabled = true
		else
			-- Método 3: Animate é suspenso e o Animator é isolado temporariamente.
			E.animate.Enabled = false
			desligarAnimators()
		end
	end

	if aviso then setStatus(aviso, AMARELO, 3) else setStatus(textoPadrao()) end
end

-- ============ CONSTRUÇÃO DE PARTS ============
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

local function setVis(lista, v) -- mostra/esconde sem mexer na Transparency real
	for _, p in ipairs(lista) do p.LocalTransparencyModifier = v and 0 or 1 end
end

-- ---------- ASAS ----------
-- Geometria no referencial da asa DIREITA: +X fora, +Y cima, +Z atrás.
-- A esquerda é espelhada em tempo de execução.
local function penaCF(orig, angDeg, tiltDeg, len)
	return CFrame.new(orig) * CFrame.Angles(rad(tiltDeg), 0, 0)
		* CFrame.Angles(0, 0, -rad(angDeg)) * CFrame.new(0, len / 2, 0)
end

local function criarAsa(i)
	local lado = (i % 2 == 1) and 1 or -1
	local tier = math.ceil(i / 2)
	local k = (tier == 1) and 1 or 0.68
	local m = Instance.new("Model")
	m.Name = "Asa" .. i
	local itens = {}

	local claro  = CONFIG.CorAsa
	local medio  = claro:Lerp(Color3.new(0.1, 0.1, 0.18), 0.35)
	local escuro = claro:Lerp(Color3.new(0.05, 0.04, 0.1), 0.7)
	local SP, NEON = Enum.Material.SmoothPlastic, Enum.Material.Neon

	local function add(classe, tam, rel, orig, cor, transp, mat, delay, ampDeg)
		local p = novaParte(classe, tam, cor, transp, mat, m)
		local A = CFrame.new(orig)
		table.insert(itens, {p = p, A = A, B = A:Inverse() * rel, delay = delay, amp = rad(ampDeg), size = tam})
		table.insert(E.partsAsas, p)
		table.insert(E.bP, p)
	end

	-- Úmero: 28° para cima/fora, tom escuro, raiz da asa
	local aU, aR = rad(28), rad(38)
	local dirU = Vector3.new(math.sin(aU), math.cos(aU), 0)
	local dirR = Vector3.new(math.sin(aR), math.cos(aR), 0)
	add("Part", Vector3.new(0.35, 1.1, 0.35) * k,
		CFrame.Angles(0, 0, -aU) * CFrame.new(0, 0.55 * k, 0),
		Vector3.zero, escuro, 0.1, SP, 0, 2)

	-- Rádio: +10° de inclinação e caimento para trás (Z +0.15)
	local tipU = dirU * 1.1 * k
	local baseR = tipU + Vector3.new(0, 0, 0.15 * k)
	add("Part", Vector3.new(0.28, 1.4, 0.28) * k,
		CFrame.new(baseR + dirR * 0.7 * k) * CFrame.Angles(0, 0, -aR),
		baseR, escuro:Lerp(medio, 0.3), 0.1, SP, 0.01, 3)

	-- 8 primárias em WedgePart (n=1 externa/longa ... n=8 interna/curta)
	for n = 1, CONFIG.QtdPrimarias do
		local f = (n - 1) / math.max(1, CONFIG.QtdPrimarias - 1)
		local len = (6.4 - 2.8 * f) * k
		local wid = (0.23 - 0.09 * f) * CONFIG.LarguraPena * k
		local esp = (0.12 - 0.035 * f) * k
		local ti = 1 - f * 0.78
		local orig = baseR + dirR * (1.45 * k * ti)
		local ang = 82 - 6.8 * (n - 1)
		local tilt = 17 + 19 * f
		local idx = CONFIG.QtdPrimarias - n
		add("WedgePart", Vector3.new(wid, len, esp), penaCF(orig, ang, tilt, len), orig,
			claro:Lerp(medio, f * 0.18), (n <= 3) and 0.28 or 0.08, SP,
			0.015 * idx, 3 + 13 * idx / math.max(1, CONFIG.QtdPrimarias - 1))
	end

	-- Secundárias: ângulo mais fechado, logo acima do úmero
	for j = 1, CONFIG.QtdSecundarias do
		local f = (j - 1) / math.max(1, CONFIG.QtdSecundarias - 1)
		local len = (2.65 - 0.55 * f) * k
		local orig = dirU * (0.28 + 0.22 * (j - 1)) * k + Vector3.new(0, 0, 0.12 * k)
		add("WedgePart", Vector3.new((0.19 - 0.055 * f) * CONFIG.LarguraPena * k, len, 0.105 * k),
			penaCF(orig, 31 - 4.2 * j, 12 + 8 * f, len), orig,
			medio:Lerp(claro, 0.25), 0.08, SP, 0.01 * j, 2 + j * 0.55)
	end

	-- Coberturas curtas sobrepostas na base (escama que dá volume)
	for c = 1, CONFIG.QtdCoberturas do
		local f = (c - 1) / math.max(1, CONFIG.QtdCoberturas - 1)
		local row = math.floor((c - 1) / 7)
		local col = (c - 1) % 7
		local orig = dirU * (0.18 + 0.34 * col) * k + Vector3.new(0, -0.08 * row, 0.12 * row)
		local len = (0.9 - 0.18 * row) * k
		add("WedgePart", Vector3.new((0.2 - 0.06 * f) * CONFIG.LarguraPena * k, len, 0.085 * k),
			penaCF(orig, 48 - 9 * col + row * 5, 4 + row * 5, len), orig,
			(c % 3 == 0) and escuro or medio, 0.04, SP, 0.005 * c, 1.5 + c * 0.12)
	end

	-- Penugem curta e densa na implantação: pequenas penas sobrepostas.
	for d = 1, CONFIG.QtdPenugem do
		local f = (d - 1) / math.max(1, CONFIG.QtdPenugem - 1)
		local orig = Vector3.new(0.12 + f * 0.82, 0.12 - (f % 3) * 0.08, 0.16 + (d % 2) * 0.07) * k
		local len = (0.42 + (d % 4) * 0.08) * k
		add("WedgePart", Vector3.new(0.13 * CONFIG.LarguraPena * k, len, 0.075 * k),
			penaCF(orig, 55 - f * 25, 18 + (d % 3) * 5, len), orig,
			claro, 0.06, SP, 0.003 * d, 2)
	end

	return {
		lado = lado, tier = tier, itens = itens, model = m,
		y = (E.r6 and 0.8 or 1.15) - (tier - 1) * 0.75,
		rollBase = rad((tier == 1) and -8 or -62),
		rollFechada = rad((tier == 1) and 160 or 150),
		yaw = rad((tier == 1) and 18 or 30),
		inicio = 1.1 + (tier - 1) * 0.1, -- asa de baixo abre 0.1s depois
		fase = (tier - 1) * 0.6,
	}
end

-- ---------- AURÉOLA ----------
local function criarAureola()
	local m = Instance.new("Model")
	m.Name = "Aureola"
	local n = math.max(1, CONFIG.QtdEspadas)
	local K, R = 0.85, 1.3
	local phi = rad(180 - CONFIG.InclinacaoLamina) -- inclinação da vertical, para fora
	local SP, METAL, NEON = Enum.Material.SmoothPlastic, Enum.Material.Metal, Enum.Material.Neon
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

-- ---------- CÍRCULO NO CHÃO (SurfaceGui) ----------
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
	local p = novaParte("Part", Vector3.new(tam, 0.05, tam), CONFIG.Cor, 1,
		Enum.Material.SmoothPlastic, workspace) -- direto no workspace, sem pasta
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

-- ============ POSICIONAMENTO DOS EFEITOS ============
local function posicionar(t)
	local hrp = E.hrp
	local base = hrp.CFrame

	-- Asas: cascata por pena => 1 BulkMoveTo para todas as parts das asas
	local idx = 0
	for _, w in ipairs(E.asas) do
		local ab = EASE.sine(clamp((t - w.inicio) / 0.3, 0, 1)) -- 0 fechada, 1 aberta
		local tw = t - w.inicio
		local fg = (ab > 0) and sin(tw * 2.2 + w.fase) * rad(9) * ab or 0
		local roll = w.rollBase + (1 - ab) * (w.rollFechada - w.rollBase) + fg
		local Pr = CFrame.new(0.45, w.y, 0.55) * CFrame.Angles(0, -w.yaw, 0)
			* CFrame.Angles(rad(8), 0, 0) * CFrame.Angles(0, 0, roll)
		for _, it in ipairs(w.itens) do
			-- amplitude 0 com a asa fechada; atraso 0.02s por índice
			local ang = (ab > 0) and sin((tw - it.delay) * 2.2 + w.fase) * it.amp * ab or 0
			local L = Pr * it.A * CFrame.Angles(0, 0, -ang) * it.B
			if w.lado < 0 then L = espelhar(L) end
			local crescimento = EASE.out(clamp((t - 0.7 - w.inicio * 0.08) / CONFIG.DuracaoCrescimento, 0, 1))
			local elastic = 1 + 0.08 * sin(math.pi * crescimento) * (1 - crescimento)
			local escala = math.max(0.015, crescimento * elastic)
			local alvo = it.size * escala
			if (it.p.Size - alvo).Magnitude > 0.002 then it.p.Size = alvo end
			idx += 1
			E.bC[idx] = base * CFrame.new(L.Position * escala) * (L - L.Position)
		end
	end
	if idx > 0 then
		workspace:BulkMoveTo(E.bP, E.bC, Enum.BulkMoveMode.FireCFrameChanged)
	end

	-- Auréola: sobe de 1 para 4.1 studs no assentamento
	local sobe = EASE.out(clamp((t - 1.1) / 0.4, 0, 1))
	local h = 1 + 3.1 * sobe + ((t > 1.5) and sin(t * 2) * 0.12 or 0)
	E.aureola:PivotTo(CFrame.new(hrp.Position + Vector3.new(0, h, 0)) * CFrame.Angles(0, t * 0.5, 0))

	-- Círculo: escala 0.2 -> 1; anel externo gira para um lado, o interno para o outro
	local pos = hrp.Position + Vector3.new(0, E.soloDy, 0)
	local cs = cfSolo(pos)
	local esc = 0.2 + 0.8 * EASE.out(clamp((t - 1.1) / 0.4, 0, 1))
	E.discoExt.Size = Vector3.new(14 * esc, 0.05, 14 * esc)
	E.discoExt.CFrame = cs * CFrame.Angles(0, t * 0.8, 0)
	E.discoInt.Size = Vector3.new(9.6 * esc, 0.05, 9.6 * esc)
	E.discoInt.CFrame = cs * CFrame.new(0, 0.02, 0) * CFrame.Angles(0, -t * 1.1, 0)

	-- Onda de choque expandindo no chão
	if E.ondaT0 then
		local a = (os.clock() - E.ondaT0) / 0.45
		if a >= 1 then
			E.ondaT0 = nil
			E.gOnda.Enabled = false
		else
			local d = 3 + 23 * EASE.out(a)
			E.onda.Size = Vector3.new(d, 0.05, d)
			E.onda.CFrame = E.ondaCF
			for _, s in ipairs(E.ondaStrokes) do s.Transparency = 0.05 + 0.95 * a end
		end
	end
end

-- ============ POSE / CENA ============
-- Escreve a Transform convertendo do referencial da peça-pai para o da junta
-- (conjuga pela rotação de C0): funciona em R15, R6 e AnimationConstraint.
local function escrever(j, T)
	local cf = j.rcInv * T * j.rc
	j.junta.Transform = cf
	j.escrito = cf
end

local function aplicarPose(t, dt)
	local hrp = E.hrp
	local v = hrp.AssemblyLinearVelocity
	local movendo = Vector3.new(v.X, 0, v.Z).Magnitude > 1
	E.mov += ((movendo and 1 or 0) - E.mov) * math.min(1, dt * 10)

	-- andar quebrado e tremor só entram DEPOIS dos 1.5s da cena
	local q = clamp((t - 1.5) / 0.3, 0, 1)
	local mov = E.mov * q

	local crouch = kf(K_CROUCH, t)
	local agach, estica = math.max(crouch, 0), math.max(-crouch, 0)
	local b, c, el = kf(K_ARMB, t), kf(K_ARMC, t), kf(K_ELB, t)
	if E.r6 then b = math.min(b * 1.14, 178); c = c * 0.8 end -- R6 não tem cotovelo
	local pitch = rad(kf(K_PITCH, t))
	local waist = rad(kf(K_WAIST, t))
	local rollBase = rad(kf(K_ROLL, t))
	local trem = (t < 1.5) and kf(K_TREM, t) or (0.03 + 0.12 * mov)

	local function balanco(ph, off)
		return (sin(t * 9 + ph) + 0.5 * sin(t * 15.7 + off) + 0.3 * sin(t * 4.3 + off * 2)) * 0.45 * mov
	end
	local sw = {[1] = balanco(0, 0.4), [-1] = balanco(math.pi, 2.1)}

	for _, j in ipairs(E.juntas) do
		local p, lado = j.papel, j.lado
		local T
		if p == "ombro" then
			T = CFrame.Angles(0, 0, lado * rad(c)) * CFrame.Angles(rad(b), 0, 0)
				* CFrame.Angles(jit(trem * 0.5), 0, jit(trem * 0.5))
		elseif p == "cotovelo" then
			T = CFrame.Angles(rad(el) + jit(trem * 0.5), 0, 0)
		elseif p == "quadril" then
			local ang = (E.r6 and rad(18) or rad(35)) * agach + sw[lado] + jit(trem)
			T = CFrame.Angles(ang, 0, 0)
		elseif p == "joelho" then
			local kn = rad(70) * agach + math.max(0, -sw[lado]) * 1.1 + math.abs(jit(trem * 0.5))
			T = CFrame.Angles(-kn, 0, 0)
		elseif p == "pescoco" then
			local roll = rollBase + sin(t * 3.1) * rad(10) * (0.6 + mov) * q + jit(trem * 0.5)
			local yaw = sin(t * 1.7) * rad(8) * q + jit(trem * 0.4)
			T = CFrame.Angles(pitch + jit(trem * 0.3), yaw, roll)
		elseif p == "cintura" then
			T = CFrame.Angles(waist + sin(t * 2.3) * rad(3) * q, 0, jit(trem * 0.2))
		elseif p == "raiz" then
			local dy = (E.r6 and 0 or 0.36) * agach - 0.25 * estica -- agacha / estica o corpo
			T = CFrame.new(0, -dy, 0)
		end
		if T then escrever(j, T) end
	end
end

-- ============ SONS / EVENTOS DA CENA ============
local function tocar(id, vol, vel)
	if not id or id == "" or not E.hrp then return end
	pcall(function()
		local s = Instance.new("Sound")
		s.SoundId = id
		s.Volume = vol
		s.PlaybackSpeed = vel
		s.Parent = E.hrp
		s:Play()
		Debris:AddItem(s, 6)
	end)
end

local function estouro() -- 0.7s
	flash(0.02, 0.5) -- flash branco forte
	setVis(E.partsAsas, true)
	for _, g in ipairs(E.gCirculo) do g.Enabled = true end
	E.ondaCF = cfSolo(E.hrp.Position + Vector3.new(0, E.soloDy + 0.03, 0))
	E.ondaT0 = os.clock()
	E.gOnda.Enabled = true
	E.shakeT0 = os.clock() -- tremor de câmera de 0.35s
	if E.particulas then
		E.particulas:Emit(14)
		E.particulas.Rate = 6
		E.particulas.Speed = NumberRange.new(1, 3)
	end
	if E.luz then E.luz.Brightness = 1 end
	tocar(CONFIG.SoundId, 1, 1) -- som de impacto
end

local function assentar() -- 1.1s
	setVis(E.partsAureola, true)
	for _, b in ipairs(E.beams) do b.Enabled = true end
	if E.luz then E.luz.Brightness = 0.6 end
end

local function tremerCamera()
	if not E.shakeT0 then return end
	local a = (os.clock() - E.shakeT0) / 0.35
	if a >= 1 then E.shakeT0 = nil return end
	local k = (1 - a) * 0.35
	local cam = workspace.CurrentCamera
	if cam then
		cam.CFrame = cam.CFrame * CFrame.new(jit(k), jit(k), 0) * CFrame.Angles(0, 0, jit(k * 0.03))
	end
end

-- ============ REVERSÃO / LIMPEZA ============
local function reverter(msg, comFlash)
	if not E.ativo then return end
	E.ativo = false

	pcall(function() RunService:UnbindFromRenderStep(NOME_POSE) end)
	pcall(function() RunService:UnbindFromRenderStep(NOME_VIGIA) end)
	for _, c in ipairs(E.conexoes) do pcall(function() c:Disconnect() end) end
	E.conexoes = {}

	-- Destrói tudo que foi criado (models e parts soltos no workspace)
	for _, o in ipairs(E.fx or {}) do pcall(function() o:Destroy() end) end
	E.fx = {}
	if E.luz then pcall(function() E.luz:Destroy() end) end
	if E.particulas then pcall(function() E.particulas:Destroy() end) end

	for _, j in ipairs(E.juntas) do
		pcall(function() j.junta.Transform = j.original or CFrame.new() end)
	end
	restaurarModoAnimacao()
	if E.hum and E.hum.Parent then
		pcall(function()
			if E.walkOrig ~= nil then E.hum.WalkSpeed = E.walkOrig end
			if E.jumpOrig ~= nil then E.hum.JumpPower = E.jumpOrig end
			if E.autoRotateOrig ~= nil then E.hum.AutoRotate = E.autoRotateOrig end
		end)
	end

	E.luz, E.particulas, E.animate = nil, nil, nil
	E.animateOriginal, E.walkOrig, E.jumpOrig, E.autoRotateOrig = nil, nil, nil, nil
	E.movimentoRestaurado = false
	E.asas, E.aureola, E.discoExt, E.discoInt, E.onda = {}, nil, nil, nil, nil
	E.partsAsas, E.partsAureola, E.beams, E.bP, E.bC = {}, {}, {}, {}, {}
	E.gCirculo, E.gOnda, E.ondaStrokes = {}, nil, {}
	E.juntas, E.animators, E.animOff = {}, {}, {}
	E.ondaT0, E.shakeT0 = nil, nil
	E.char, E.hum, E.hrp = nil, nil, nil

	atualizarBotao()
	if comFlash then flash(0.4, 0.3) end
	if msg and msg ~= "" then setStatus(msg, nil, 2.5) else setStatus("") end
end

-- ============ LOOP PRINCIPAL (BindToRenderStep acima da câmera) ============
local function passo(dt)
	if not (E.char and E.char.Parent and E.hum and E.hum.Parent and E.hrp and E.hrp.Parent) then
		reverter("personagem removido", false)
		return
	end
	local t = os.clock() - E.t0
	E.t = t
	E.frame += 1

	if t >= 0.7 and not E.f1 then E.f1 = true; estouro() end
	if t >= 1.1 and not E.f2 then E.f2 = true; assentar() end
	if t >= CONFIG.DuracaoPose and not E.f3 then
		E.f3 = true
		if E.hum and E.hum.Parent then
			pcall(function()
				E.hum.WalkSpeed = (CONFIG.WalkSpeed > 0) and CONFIG.WalkSpeed or (E.walkOrig or 16)
				if E.jumpOrig ~= nil then E.hum.JumpPower = E.jumpOrig end
				if E.autoRotateOrig ~= nil then E.hum.AutoRotate = E.autoRotateOrig end
			end)
			E.movimentoRestaurado = true
		end
		setStatus(textoPadrao())
	end

	if E.frame % 3 == 0 then atualizarSolo() end
	if E.metodo == 2 then pararTracks() end
	if #E.juntas > 0 then aplicarPose(t, dt) end
	posicionar(t)
	tremerCamera()
end

local function aoRenderizar(dt)
	if not E.ativo then return end
	local ok, err = pcall(passo, dt)
	if not ok then
		E.erros += 1
		if not E.primeiroErro then
			E.primeiroErro = tostring(err)
			setStatus("Erro: " .. E.primeiroErro, VERMELHO)
		elseif E.erros % 60 == 0 then
			setStatus(("Erros: %d | primeiro: %s"):format(E.erros, E.primeiroErro), VERMELHO)
		end
		if E.erros >= 300 then reverter("muitos erros, forma revertida", false) end
	end
end

-- Vigia da pose: roda DEPOIS de tudo e confere se alguém sobrescreveu as juntas
local function iguais(a, b)
	return (a.Position - b.Position).Magnitude < 1e-3
		and a.RightVector:Dot(b.RightVector) > 0.9999
		and a.UpVector:Dot(b.UpVector) > 0.9999
end

local function vigia()
	if not E.ativo or E.t < 0.1 then return end
	if E.grace > 0 then E.grace -= 1 return end
	local total, ruins = 0, 0
	for _, j in ipairs(E.juntas) do
		if j.escrito then
			total += 1
			if not iguais(j.junta.Transform, j.escrito) then ruins += 1 end
		end
	end
	if total == 0 then return end
	if ruins / total > 0.4 then E.ruinsSeq += 1 else E.ruinsSeq = 0 end
	if E.ruinsSeq >= 6 then
		if E.metodo < 3 then
			definirMetodo(E.metodo + 1, "pose sobrescrita -> método " .. (E.metodo + 1))
		elseif not E.avisou then
			E.avisou = true
			E.ruinsSeq = 0
			setStatus("pose ainda sobrescrita mesmo no método 3", VERMELHO, 5)
		end
	end
end

-- ============ ATIVAÇÃO ============
local function construir(char, hum, hrp)
	E.ativo = true
	E.char, E.hum, E.hrp = char, hum, hrp
	E.r6 = hum.RigType == Enum.HumanoidRigType.R6
	E.erros, E.primeiroErro, E.frame, E.mov, E.t = 0, nil, 0, 0, 0
	E.f1, E.f2, E.f3 = false, false, false
	E.metodo, E.grace, E.ruinsSeq, E.avisou, E.nParts = 1, 15, 0, false, 0
	E.partsAsas, E.partsAureola, E.beams, E.bP, E.bC = {}, {}, {}, {}, {}
	E.gCirculo, E.ondaStrokes, E.animOff, E.animators = {}, {}, {}, {}
	E.fx = {} -- lista de tudo que será destruído na reversão

	-- WalkSpeed: NÃO zera; HumanoidRootPart NÃO é ancorado
	E.walkOrig = hum.WalkSpeed
	E.jumpOrig = hum.JumpPower
	E.autoRotateOrig = hum.AutoRotate
	E.movimentoRestaurado = false
	hum.WalkSpeed = 0
	pcall(function() hum.JumpPower = 0 end)
	hum.AutoRotate = false

	-- Raycast do círculo: exclui o personagem (as parts de efeito têm CanQuery=false)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = {char}
	rp.IgnoreWater = true
	E.rayParams = rp

	-- Procura juntas (Motor6D ou AnimationConstraint) e todos os Animators
	E.juntas = {}
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("Motor6D") or d:IsA("AnimationConstraint") then
			local info = MAPA[d.Name]
			if info then
				local c0 = d.C0
				local rc = c0 - c0.Position
				table.insert(E.juntas, {junta = d, papel = info[1], lado = info[2], rc = rc, rcInv = rc:Inverse(), original = d.Transform})
			end
		elseif d:IsA("Animator") then
			table.insert(E.animators, d)
		end
	end

	-- Só desliga o Animate se achou juntas
	local animate = char:FindFirstChild("Animate")
	if #E.juntas > 0 then
		if animate and animate:IsA("LocalScript") then
			E.animate = animate
			E.animateOriginal = animate.Enabled
		end
	else
		warn("[Forma] Nenhuma junta encontrada; Animate mantido ligado.")
		setStatus("Nenhuma junta encontrada: pose desativada, Animate mantido", VERMELHO, 4)
	end

	-- Constrói tudo, parenta e posiciona NO MESMO FRAME (nada fica na origem)
	E.asas = {}
	for i = 1, math.clamp(CONFIG.QtdAsas, 0, 8) do
		local w = criarAsa(i)
		w.model.Parent = workspace
		table.insert(E.fx, w.model)
		table.insert(E.asas, w)
	end
	E.aureola = criarAureola()
	E.aureola.Parent = workspace
	table.insert(E.fx, E.aureola)

	E.discoExt = criarDisco("CirculoExterno", 14, desenharExterno)
	E.discoInt = criarDisco("CirculoInterno", 9.6, desenharInterno)
	E.gCirculo = {E.discoExt:FindFirstChildOfClass("SurfaceGui"), E.discoInt:FindFirstChildOfClass("SurfaceGui")}
	local onda, gOnda = criarDisco("Onda", 12, function(g)
		E.ondaStrokes = {anel(g, 0.96, 18, 0.05), anel(g, 0.8, 6, 0.3)}
	end)
	E.onda, E.gOnda = onda, gOnda

	-- Método inicial aplicado explicitamente, sem herdar estado de outra estratégia.
	if E.animate and E.animate.Parent then E.animate.Enabled = false end

	E.t0 = os.clock()
	atualizarSolo()
	posicionar(0)
	if #E.juntas > 0 then aplicarPose(0, 1 / 60) end -- já posado antes do 1º frame

	-- Tudo oculto até o estouro (asas/círculo) e o assentamento (auréola)
	setVis(E.partsAsas, false)
	setVis(E.partsAureola, false)

	if E.nParts > 140 then warn("[Forma] orçamento de parts excedido: " .. E.nParts) end
	print("[Forma] parts de efeito: " .. E.nParts)

	-- Luz fraca (única) e partículas discretas (carga: sobem mais rápido)
	local luz = Instance.new("PointLight")
	luz.Color = CONFIG.Cor
	luz.Brightness = 0.6
	luz.Range = 9
	luz.Shadows = false
	luz.Parent = hrp
	E.luz = luz

	local pe = Instance.new("ParticleEmitter")
	pe.Color = ColorSequence.new(CONFIG.Cor)
	pe.Rate = 14
	pe.Lifetime = NumberRange.new(0.8, 1.3)
	pe.Speed = NumberRange.new(5, 8)
	pe.SpreadAngle = Vector2.new(25, 25)
	pe.Acceleration = Vector3.new(0, 4, 0)
	pe.LightEmission = 0.3
	pe.Size = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.25), NumberSequenceKeypoint.new(1, 0)})
	pe.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0, 0.5), NumberSequenceKeypoint.new(1, 1)})
	pe.Parent = hrp
	E.particulas = pe

	-- Som grave de carga
	tocar(CONFIG.SomCarga ~= "" and CONFIG.SomCarga or CONFIG.SoundId, 0.7, 0.5)

	-- Loop acima da câmera + vigia depois de tudo
	RunService:BindToRenderStep(NOME_POSE, Enum.RenderPriority.Camera.Value + 10, aoRenderizar)
	local okV = pcall(function()
		RunService:BindToRenderStep(NOME_VIGIA, Enum.RenderPriority.Last.Value + 100, vigia)
	end)
	if not okV then RunService:BindToRenderStep(NOME_VIGIA, Enum.RenderPriority.Last.Value, vigia) end

	table.insert(E.conexoes, hum.Died:Connect(function()
		reverter("revertido (morreu)", false)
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
		reverter("", false)
		setStatus("Erro ao ativar: " .. tostring(err), VERMELHO, 6)
		warn("[Forma] " .. tostring(err))
	end
end

local function alternar()
	if E.ativo then reverter("revertido", true) else ativar() end
end

-- ============ ENTRADAS ============
botao.Activated:Connect(alternar) -- toque e mouse

botaoMetodo.Activated:Connect(function() -- troca manual de método para testar
	if E.ativo then definirMetodo(E.metodo % 3 + 1) end
end)

UIS.InputBegan:Connect(function(input, gpe)
	if gpe or UIS:GetFocusedTextBox() then return end
	if input.KeyCode == Enum.KeyCode.F then alternar() end
end)

-- Limpa ao personagem ser removido (respawn/reset)
player.CharacterRemoving:Connect(function(c)
	if E.ativo and E.char == c then reverter("", false) end
end)

atualizarBotao()
