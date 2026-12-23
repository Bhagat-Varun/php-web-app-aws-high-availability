<?php
declare(strict_types=1);

/**
 * Runtime configuration is generated at boot by scripts/user-data.sh from
 * SSM Parameter Store into /etc/php-app/config.php (mode 0600, root:apache).
 * No credentials are ever stored in this repository or in the S3 app bundle.
 */
$configFile = '/etc/php-app/config.php';
if (!is_file($configFile)) {
    http_response_code(500);
    header('Content-Type: text/plain; charset=utf-8');
    exit("Application configuration missing. Check EC2 user data / SSM Parameter Store.\n");
}

return require $configFile;
