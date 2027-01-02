# The Bambu X2D's access code. The printer, its server (Bambuddy) and the slicer are an app of
# ai-box-apps (apps/bambuddy), which adds the printer to Bambuddy with this code.
{
  # The printer's LAN password for MQTT, FTPS and the camera: the password field of
  # "Bambu LAN Mode Settings".
  aiBox.hermesSecrets = ''
    # Bambu X2D LAN access code (ai-box-apps, apps/bambuddy)
    BAMBU_X2D_ACCESS_CODE={{ op://ai-assistant/tdecu3s5ihyjpnnst3fvhqjaxa/password }}
  '';
}
