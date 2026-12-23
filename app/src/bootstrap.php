<?php
declare(strict_types=1);

require_once __DIR__ . '/DbSessionHandler.php';
require_once __DIR__ . '/Metadata.php';
require_once __DIR__ . '/S3Uploader.php';

$config = require __DIR__ . '/../config.php';

date_default_timezone_set('UTC');
ini_set('display_errors', '0');
ini_set('log_errors', '1');

$pdo = new PDO(
    sprintf(
        'mysql:host=%s;port=%d;dbname=%s;charset=utf8mb4',
        $config['db_host'],
        (int) $config['db_port'],
        $config['db_name']
    ),
    $config['db_user'],
    $config['db_password'],
    [
        PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        PDO::ATTR_EMULATE_PREPARES   => false,
    ]
);

// DB-backed sessions shared by every EC2 instance in the Auto Scaling Group.
if (session_status() === PHP_SESSION_NONE) {
    session_name('PHPSESSID');
    session_set_cookie_params([
        'lifetime' => 0,
        'path'     => '/',
        'httponly' => true,
        'samesite' => 'Lax',
        'secure'   => false, // HTTP ALB; set true when terminating HTTPS
    ]);
    session_set_save_handler(new DbSessionHandler($pdo), true);
    session_start();
}

if (empty($_SESSION['csrf_token'])) {
    $_SESSION['csrf_token'] = bin2hex(random_bytes(32));
}

$s3 = new S3Uploader($config);
$identity = Metadata::identity();
