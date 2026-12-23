final: prev:
let
  kde = prev.kdePackages;
  qmlPath = prev.lib.makeSearchPath "lib/qt-6/qml" [
    kde.kdeconnect-kde
    kde.plasma-workspace
    kde.libplasma
    kde.kirigami
    kde.kdeclarative
  ];
in
{
  kdePackages = kde // {
    plasma-bigscreen = kde.plasma-bigscreen.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        envFile="$out/bin/plasma-bigscreen-common-env"
        substituteInPlace "$out/bin/plasma-bigscreen-wayland" \
          --replace-fail '. plasma-bigscreen-common-env' ". $envFile" \
          --replace-fail 'startplasma-wayland ' 'exec ${kde.plasma-workspace}/bin/startplasma-wayland '

        # Set imports after /etc/profile and before the settings helper runs.
        substituteInPlace "$envFile" \
          --replace-fail 'QT_QPA_PLATFORM=offscreen plasma-bigscreen-envmanager' \
            'export QML_IMPORT_PATH="'"$out"'/lib/qt-6/qml:${qmlPath}''${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}"
        export QML2_IMPORT_PATH="'"$out"'/lib/qt-6/qml:${qmlPath}''${QML2_IMPORT_PATH:+:$QML2_IMPORT_PATH}"
        QT_QPA_PLATFORM=offscreen '"$out"'/bin/plasma-bigscreen-envmanager'
      '';
    });
  };
}
