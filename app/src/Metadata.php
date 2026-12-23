<?php
declare(strict_types=1);

/**
 * Reads EC2 instance metadata using IMDSv2 (token required).
 * Used by the UI and /health.php to show which instance/AZ served a request.
 */
final class Metadata
{
    private static ?string $token = null;
    private static array $cache = [];

    private static function token(): ?string
    {
        if (self::$token !== null) {
            return self::$token;
        }
        $ch = curl_init('http://169.254.169.254/latest/api/token');
        curl_setopt_array($ch, [
            CURLOPT_CUSTOMREQUEST  => 'PUT',
            CURLOPT_HTTPHEADER     => ['X-aws-ec2-metadata-token-ttl-seconds: 300'],
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_CONNECTTIMEOUT_MS => 500,
            CURLOPT_TIMEOUT_MS     => 1000,
        ]);
        $token = curl_exec($ch);
        curl_close($ch);
        self::$token = (is_string($token) && $token !== '') ? $token : null;
        return self::$token;
    }

    public static function get(string $path): string
    {
        if (isset(self::$cache[$path])) {
            return self::$cache[$path];
        }
        $token = self::token();
        if ($token === null) {
            return self::$cache[$path] = 'unknown';
        }
        $ch = curl_init('http://169.254.169.254/latest/meta-data/' . ltrim($path, '/'));
        curl_setopt_array($ch, [
            CURLOPT_HTTPHEADER     => ['X-aws-ec2-metadata-token: ' . $token],
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_CONNECTTIMEOUT_MS => 500,
            CURLOPT_TIMEOUT_MS     => 1000,
        ]);
        $value = curl_exec($ch);
        curl_close($ch);
        return self::$cache[$path] = (is_string($value) && $value !== '') ? $value : 'unknown';
    }

    public static function identity(): array
    {
        return [
            'instance_id' => self::get('instance-id'),
            'az'          => self::get('placement/availability-zone'),
            'private_ip'  => self::get('local-ipv4'),
        ];
    }
}
