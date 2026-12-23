<?php
declare(strict_types=1);

/**
 * S3 access through the EC2 IAM Instance Role via AWS CLI v2.
 * Uses temporary role credentials automatically - zero access keys in code,
 * on disk, or in environment variables. Traffic to S3 uses the Gateway VPC
 * Endpoint configured in Phase 1.
 */
final class S3Uploader
{
    private const MIME_TO_EXT = [
        'image/jpeg' => 'jpg',
        'image/png'  => 'png',
        'image/gif'  => 'gif',
        'image/webp' => 'webp',
    ];

    private const EXT_TO_MIME = [
        'jpg'  => 'image/jpeg',
        'png'  => 'image/png',
        'gif'  => 'image/gif',
        'webp' => 'image/webp',
    ];

    public function __construct(private array $config)
    {
    }

    public function allowedMimeTypes(): array
    {
        return array_keys(self::MIME_TO_EXT);
    }

    public function extensionForMime(string $mime): ?string
    {
        return self::MIME_TO_EXT[$mime] ?? null;
    }

    /** @return array{0:string,1:string}|null [object key, MIME type] */
    public function upload(array $file): ?array
    {
        if (($file['error'] ?? UPLOAD_ERR_NO_FILE) === UPLOAD_ERR_NO_FILE) {
            return null;
        }
        if (($file['error'] ?? UPLOAD_ERR_OK) !== UPLOAD_ERR_OK) {
            throw new RuntimeException('Upload failed with error code ' . (int) $file['error']);
        }
        if ((int) ($file['size'] ?? 0) > 5 * 1024 * 1024) {
            throw new RuntimeException('Image must be smaller than 5 MB.');
        }
        $tmp = (string) ($file['tmp_name'] ?? '');
        if ($tmp === '' || !is_uploaded_file($tmp)) {
            throw new RuntimeException('Invalid uploaded file.');
        }
        $mime = (string) (new finfo(FILEINFO_MIME_TYPE))->file($tmp);
        $ext = $this->extensionForMime($mime);
        if ($ext === null) {
            throw new RuntimeException('Only JPEG, PNG, GIF and WebP images are allowed.');
        }

        $key = 'uploads/' . bin2hex(random_bytes(16)) . '.' . $ext;
        $this->run([
            'put-object',
            '--bucket', $this->config['s3_bucket'],
            '--key', $key,
            '--body', $tmp,
            '--content-type', $mime,
        ]);
        return [$key, $mime];
    }

    public function downloadToTempFile(string $key): ?string
    {
        $dest = tempnam(sys_get_temp_dir(), 'student-img-');
        if ($dest === false) {
            throw new RuntimeException('Cannot create temporary file.');
        }
        try {
            $this->run([
                'get-object',
                '--bucket', $this->config['s3_bucket'],
                '--key', $key,
                $dest, // positional outfile argument (not --dest)
            ]);
            return $dest;
        } catch (Throwable $e) {
            @unlink($dest);
            throw $e;
        }
    }

    public function delete(string $key): void
    {
        if (!preg_match('#^uploads/[a-f0-9]{32}\.(jpg|png|gif|webp)$#', $key)) {
            return;
        }
        try {
            $this->run([
                'delete-object',
                '--bucket', $this->config['s3_bucket'],
                '--key', $key,
            ]);
        } catch (Throwable) {
            // Best-effort cleanup; do not fail the database delete.
        }
    }

    private function run(array $args): void
    {
        $cmd = array_merge(['aws', 's3api'], $args, [
            '--region', $this->config['region'],
            '--output', 'json',
        ]);
        $descriptors = [0 => ['pipe', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']];
        $pipes = [];
        $process = proc_open($cmd, $descriptors, $pipes);
        if (!is_resource($process)) {
            throw new RuntimeException('Unable to start AWS CLI.');
        }
        fclose($pipes[0]);
        $stdout = stream_get_contents($pipes[1]);
        $stderr = stream_get_contents($pipes[2]);
        fclose($pipes[1]);
        fclose($pipes[2]);
        $code = proc_close($process);
        if ($code !== 0) {
            throw new RuntimeException('AWS CLI S3 error: ' . trim((string) $stderr));
        }
    }
}
