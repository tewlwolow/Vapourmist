return mwse.loadConfig(
    "Vapourmist",
    {
        modEnabled = true,
        speedCoefficient = 100,
        debugLogOn = false,
        clouds = true,
        mistShader = true,
        mistNIF = true,
        interior = true,
        alphaFix = true,
        cloudyWeathers = {
            ["Cloudy"] = true,
            ["Rain"] = true,
            ["Thunderstorm"] = true,
        },
        mistyWeathers = {
            ["Foggy"] = true,
            ["Overcast"] = true,
        },
        blockedCloud = {
            ["Ashstorm"] = true,
            ["Blight"] = true,
        },
        blockedMist = {
            ["Ashstorm"] = true,
            ["Blight"] = true,
            ["Snow"] = true,
            ["Blizzard"] = true,
            ["Rain"] = true,
            ["Thunderstorm"] = true,
        },
        blockedInteriors = {},
    }
)
