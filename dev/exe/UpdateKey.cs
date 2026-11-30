// Адрес version.json и открытый ключ для проверки обновлений.
// Закрытый ключ к нему хранится отдельно (папка «Ключ обновлений (не передавать)») и нужен только для выпуска версий.
static class UpdateKey
{
    // Пусто = адрес берётся из настроек программы (Установить на этот ПК > адрес version.json).
    public const string DefaultUrl = "https://raw.githubusercontent.com/rossofrost98-lgtm/syswell/main/release/version.json";
    public const string PublicKeyXml = "<RSAKeyValue><Modulus>oITHuPVCL0hFHikGP7v7AoQihykswzrkqFV27UrtreSRGRKVAVWOjIbS8Gcq3Xf11WHmw5aiCyXo1vcB6nyo6B1/exy0abOjb13wMriHI4NyhP4DCVP3YCs+Rd+KaXKh3i4JcZPAOgBb1BKM/AIiljftwt+ygOwfrFGcrkVvI4zNC7mURKXOGwr4Ajwdg0GW10rTvi0Rvkl1KnOW4HOuiI9TbuoeJ1pKm7ixHr9miBiYk1bN2kF6EyHKBYgWNDjpw898iTgbiRoSz9dEYZ09Pyo2uFVTymX2McicTdPZcPZPzBmHAqkQqrzamG43nL2HbjIu89JkpMbL1qBzf2VPX5iD0HoAPWY8g4mubtglBKrXLmLLGO+uRcmzS05CWuBziEvPuhdnVNPCvfo0hrq+3FxyeyYbCvJPn7xKDe5OFXq8sgkkdPjiHlGhnaHCNwyJDLnEV8LQpaM/EsGq20YUw3xx0PAn/S3I5QWVhFh9i1Y/l2wmp/Uq5rKOK3J6BiWb</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>";
}
