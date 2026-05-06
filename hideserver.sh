#!/bin/bash
################################################################################
# Script : Pterodactyl Installer + Hide Server Feature
# Author : Custom
# Deskripsi : Menu install panel, lalu terapkan fitur sembunyikan server dari admin
################################################################################

set -e

# Warna output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Cek root
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Jalankan sebagai root (sudo su).${NC}"
    exit 1
fi

# Direktori panel (asumsi default)
PANEL_DIR="/var/www/pterodactyl"

# Fungsi tampilkan menu
show_menu() {
    clear
    echo -e "${GREEN}====================================${NC}"
    echo -e "${GREEN}  PTERODACTYL HIDE SERVER TOOLS     ${NC}"
    echo -e "${GREEN}====================================${NC}"
    echo "1. Install Pterodactyl Panel + Wings"
    echo "2. Pasang Fitur Sembunyi Server (Anti Intip)"
    echo "3. Keluar"
    read -p "Pilih [1-3]: " menu_choice
}

# ------------------------------------------------------------------------------
# Fungsi 1: Install Pterodactyl (pakai skrip resmi)
# ------------------------------------------------------------------------------
install_panel() {
    echo -e "${YELLOW}Memulai instalasi Pterodactyl Panel...${NC}"
    # Pastikan curl ada
    apt-get update -y && apt-get install -y curl

    # Jalankan installer resmi (tanpa wings, bisa ditambah manual)
    bash <(curl -s https://pterodactyl-installer.se) <<EOF
1
y
y
y
EOF
# Anda bisa sesuaikan input otomatis sesuai kebutuhan installer resmi.
# Jika diperlukan, jalankan juga installer wings secara terpisah.
    echo -e "${GREEN}Instalasi Panel selesai. Silakan set Wings secara manual jika belum.${NC}"
}

# ------------------------------------------------------------------------------
# Fungsi 2: Pasang fitur anti intip (hide server)
# ------------------------------------------------------------------------------
apply_hide_feature() {
    echo -e "${YELLOW}Memasang fitur sembunyikan server...${NC}"

    # Pastikan di direktori panel
    if [ ! -d "$PANEL_DIR" ]; then
        echo -e "${RED}Panel tidak ditemukan di $PANEL_DIR. Install dulu.${NC}"
        return 1
    fi
    cd "$PANEL_DIR"

    # 1. Pastikan kolom is_hidden ada di tabel servers
    echo "Cek kolom is_hidden..."
    if ! php artisan tinker --execute="echo Schema::hasColumn('servers', 'is_hidden') ? 'ada' : 'tidak';" 2>/dev/null | grep -q "ada"; then
        echo "Kolom is_hidden belum ada. Menambahkan via migration..."
        # Buat migration file
        MIG_NAME=$(date +%Y_%m_%d_%H%M%S)_add_is_hidden_to_servers_table.php
        cat > database/migrations/$MIG_NAME <<EOF
<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Database\Schema\Blueprint;
use Illuminate\Support\Facades\Schema;

class AddIsHiddenToServersTable extends Migration
{
    public function up()
    {
        Schema::table('servers', function (Blueprint \$table) {
            \$table->boolean('is_hidden')->default(false);
        });
    }

    public function down()
    {
        Schema::table('servers', function (Blueprint \$table) {
            \$table->dropColumn('is_hidden');
        });
    }
}
EOF
        php artisan migrate --force
        echo -e "${GREEN}Kolom is_hidden berhasil ditambahkan.${NC}"
    else
        echo "Kolom sudah ada."
    fi

    # 2. Backup file asli
    mkdir -p storage/backup_hide_feature
    cp app/Policies/ServerPolicy.php storage/backup_hide_feature/ServerPolicy.php.bak 2>/dev/null || true
    cp app/Http/Controllers/Api/Client/Servers/ServerController.php storage/backup_hide_feature/ServerController.php.bak 2>/dev/null || true
    cp app/Http/Controllers/Api/Client/ClientController.php storage/backup_hide_feature/ClientController.php.bak 2>/dev/null || true
    cp routes/api-client.php storage/backup_hide_feature/api-client.php.bak 2>/dev/null || true
    cp resources/scripts/components/server/settings/SettingsContainer.tsx storage/backup_hide_feature/SettingsContainer.tsx.bak 2>/dev/null || true

    echo "Backup selesai."

    # 3. Ganti file-file dengan versi anti intip (pastikan script ini memiliki file di dalamnya)
    # Untuk memudahkan, kita tulis langsung isi file dari script ini.

    # --- ServerPolicy.php ---
    cat > app/Policies/ServerPolicy.php << 'PHPEOF'
<?php

namespace Pterodactyl\Policies;

use Pterodactyl\Models\User;
use Pterodactyl\Models\Server;

class ServerPolicy
{
    protected function checkPermission(User $user, Server $server, string $permission): bool
    {
        $subuser = $server->subusers->where('user_id', $user->id)->first();
        if (!$subuser || empty($permission)) {
            return false;
        }
        return in_array($permission, $subuser->permissions);
    }

    public function before(User $user, string $ability, Server $server): bool
    {
        // Owner selalu boleh
        if ($server->owner_id === $user->id) {
            return true;
        }
        // Block semua jika di-hide
        if ($server->is_hidden) {
            return false;
        }
        // Root admin tetap bisa (opsional, bisa dipindahkan di atas)
        if ($user->root_admin) {
            return true;
        }
        return $this->checkPermission($user, $server, $ability);
    }

    public function __call(string $name, mixed $arguments)
    {
        // do nothing
    }
}
PHPEOF

    # --- ServerController.php (Api Client) ---
    cat > app/Http/Controllers/Api/Client/Servers/ServerController.php << 'PHPEOF'
<?php

namespace Pterodactyl\Http\Controllers\Api\Client\Servers;

use Pterodactyl\Models\Server;
use Pterodactyl\Transformers\Api\Client\ServerTransformer;
use Pterodactyl\Services\Servers\GetUserPermissionsService;
use Pterodactyl\Http\Controllers\Api\Client\ClientApiController;
use Pterodactyl\Http\Requests\Api\Client\Servers\GetServerRequest;

class ServerController extends ClientApiController
{
    public function __construct(private GetUserPermissionsService $permissionsService)
    {
        parent::__construct();
    }

    public function index(GetServerRequest $request, Server $server): array
    {
        if ($server->is_hidden && $request->user()->id !== $server->owner_id) {
            abort(403, 'Server ini disembunyikan oleh pemilik.');
        }

        return $this->fractal->item($server)
            ->transformWith($this->getTransformer(ServerTransformer::class))
            ->addMeta([
                'is_server_owner' => $request->user()->id === $server->owner_id,
                'user_permissions' => $this->permissionsService->handle($server, $request->user()),
            ])
            ->toArray();
    }
}
PHPEOF

    # --- ClientController.php ---
    cat > app/Http/Controllers/Api/Client/ClientController.php << 'PHPEOF'
<?php

namespace Pterodactyl\Http\Controllers\Api\Client;

use Pterodactyl\Models\Server;
use Pterodactyl\Models\Permission;
use Spatie\QueryBuilder\QueryBuilder;
use Spatie\QueryBuilder\AllowedFilter;
use Pterodactyl\Models\Filters\MultiFieldServerFilter;
use Pterodactyl\Transformers\Api\Client\ServerTransformer;
use Pterodactyl\Http\Requests\Api\Client\GetServersRequest;

class ClientController extends ClientApiController
{
    public function __construct()
    {
        parent::__construct();
    }

    public function index(GetServersRequest $request): array
    {
        $user = $request->user();
        $transformer = $this->getTransformer(ServerTransformer::class);

        $builder = QueryBuilder::for(
            Server::query()->with($this->getIncludesForTransformer($transformer, ['node']))
        )->allowedFilters([
            'uuid',
            'name',
            'description',
            'external_id',
            AllowedFilter::custom('*', new MultiFieldServerFilter()),
        ]);

        $type = $request->input('type');
        if (in_array($type, ['admin', 'admin-all'])) {
            if (!$user->root_admin) {
                $builder->whereRaw('1 = 2');
            } else {
                if ($type !== 'admin-all') {
                    $builder->whereNotIn('servers.id', $user->accessibleServers()->pluck('id')->all());
                }
                // Filter hidden
                $builder->where(function ($query) use ($user) {
                    $query->where('servers.owner_id', $user->id)
                          ->orWhere('servers.is_hidden', false);
                });
            }
        } elseif ($type === 'owner') {
            $builder->where('servers.owner_id', $user->id);
        } else {
            $builder->whereIn('servers.id', $user->accessibleServers()->pluck('id')->all());
            // Filter hidden
            $builder->where(function ($query) use ($user) {
                $query->where('servers.owner_id', $user->id)
                      ->orWhere('servers.is_hidden', false);
            });
        }

        $servers = $builder->paginate(min($request->query('per_page', 50), 100))->appends($request->query());
        return $this->fractal->transformWith($transformer)->collection($servers)->toArray();
    }

    public function permissions(): array
    {
        return [
            'object' => 'system_permissions',
            'attributes' => [
                'permissions' => Permission::permissions(),
            ],
        ];
    }
}
PHPEOF

    # --- ToggleHideController (buat baru) ---
    cat > app/Http/Controllers/Api/Client/Servers/ToggleHideController.php << 'PHPEOF'
<?php

namespace Pterodactyl\Http\Controllers\Api\Client\Servers;

use Illuminate\Http\JsonResponse;
use Pterodactyl\Models\Server;
use Illuminate\Http\Request;
use Illuminate\Routing\Controller;

class ToggleHideController extends Controller
{
    public function toggle(Request $request, Server $server): JsonResponse
    {
        if ($request->user()->id !== $server->owner_id) {
            return response()->json(['error' => 'Bukan pemilik server'], 403);
        }

        $server->is_hidden = !$server->is_hidden;
        $server->save();

        return response()->json([
            'success' => true,
            'hidden' => $server->is_hidden,
        ]);
    }
}
PHPEOF

    # --- routes/api-client.php (dengan tambahan import + route) ---
    cat > routes/api-client.php << 'PHPEOF'
<?php

use Pterodactyl\Enum\ResourceLimit;
use Illuminate\Support\Facades\Route;
use Pterodactyl\Http\Controllers\Api\Client;
use Pterodactyl\Http\Controllers\Api\Client\Servers\ToggleHideController;
use Pterodactyl\Http\Middleware\Activity\ServerSubject;
use Pterodactyl\Http\Middleware\Activity\AccountSubject;
use Pterodactyl\Http\Middleware\RequireTwoFactorAuthentication;
use Pterodactyl\Http\Middleware\Api\Client\Server\ResourceBelongsToServer;
use Pterodactyl\Http\Middleware\Api\Client\Server\AuthenticateServerAccess;

Route::get('/', [Client\ClientController::class, 'index'])->name('api:client.index');
Route::get('/permissions', [Client\ClientController::class, 'permissions']);

Route::prefix('/account')->middleware(AccountSubject::class)->group(function () {
    Route::prefix('/')->withoutMiddleware(RequireTwoFactorAuthentication::class)->group(function () {
        Route::get('/', [Client\AccountController::class, 'index'])->name('api:client.account');
        Route::get('/two-factor', [Client\TwoFactorController::class, 'index']);
        Route::post('/two-factor', [Client\TwoFactorController::class, 'store']);
        Route::post('/two-factor/disable', [Client\TwoFactorController::class, 'delete']);
    });

    Route::put('/email', [Client\AccountController::class, 'updateEmail'])->name('api:client.account.update-email');
    Route::put('/password', [Client\AccountController::class, 'updatePassword'])->name('api:client.account.update-password');

    Route::get('/activity', Client\ActivityLogController::class)->name('api:client.account.activity');

    Route::get('/api-keys', [Client\ApiKeyController::class, 'index']);
    Route::post('/api-keys', [Client\ApiKeyController::class, 'store']);
    Route::delete('/api-keys/{identifier}', [Client\ApiKeyController::class, 'delete']);

    Route::prefix('/ssh-keys')->group(function () {
        Route::get('/', [Client\SSHKeyController::class, 'index']);
        Route::post('/', [Client\SSHKeyController::class, 'store']);
        Route::post('/remove', [Client\SSHKeyController::class, 'delete']);
    });
});

Route::group([
    'prefix' => '/servers/{server}',
    'middleware' => [
        ServerSubject::class,
        AuthenticateServerAccess::class,
        ResourceBelongsToServer::class,
    ],
], function () {
    Route::get('/', [Client\Servers\ServerController::class, 'index'])->name('api:client:server.view');
    Route::post('/toggle-hide', [ToggleHideController::class, 'toggle']);

    Route::middleware([ResourceLimit::Websocket->middleware()])
        ->get('/websocket', Client\Servers\WebsocketController::class)
        ->name('api:client:server.ws');
    Route::get('/resources', Client\Servers\ResourceUtilizationController::class)->name('api:client:server.resources');
    Route::get('/activity', Client\Servers\ActivityLogController::class)->name('api:client:server.activity');

    Route::post('/command', [Client\Servers\CommandController::class, 'index']);
    Route::post('/power', [Client\Servers\PowerController::class, 'index']);

    Route::group(['prefix' => '/databases'], function () {
        Route::get('/', [Client\Servers\DatabaseController::class, 'index']);
        Route::middleware([ResourceLimit::Database->middleware()])
            ->post('/', [Client\Servers\DatabaseController::class, 'store']);
        Route::post('/{database}/rotate-password', [Client\Servers\DatabaseController::class, 'rotatePassword']);
        Route::delete('/{database}', [Client\Servers\DatabaseController::class, 'delete']);
    });

    Route::group(['prefix' => '/files'], function () {
        Route::get('/list', [Client\Servers\FileController::class, 'directory']);
        Route::get('/contents', [Client\Servers\FileController::class, 'contents']);
        Route::get('/download', [Client\Servers\FileController::class, 'download']);
        Route::put('/rename', [Client\Servers\FileController::class, 'rename']);
        Route::post('/copy', [Client\Servers\FileController::class, 'copy']);
        Route::post('/write', [Client\Servers\FileController::class, 'write']);
        Route::post('/compress', [Client\Servers\FileController::class, 'compress']);
        Route::post('/decompress', [Client\Servers\FileController::class, 'decompress']);
        Route::post('/delete', [Client\Servers\FileController::class, 'delete']);
        Route::post('/create-folder', [Client\Servers\FileController::class, 'create']);
        Route::post('/chmod', [Client\Servers\FileController::class, 'chmod']);
        Route::middleware([ResourceLimit::FilePull->middleware()])
            ->post('/pull', [Client\Servers\FileController::class, 'pull']);
        Route::get('/upload', Client\Servers\FileUploadController::class);
    });

    Route::group(['prefix' => '/schedules'], function () {
        Route::get('/', [Client\Servers\ScheduleController::class, 'index']);
        Route::middleware([ResourceLimit::Schedule->middleware()])
            ->post('/', [Client\Servers\ScheduleController::class, 'store']);
        Route::get('/{schedule}', [Client\Servers\ScheduleController::class, 'view']);
        Route::post('/{schedule}', [Client\Servers\ScheduleController::class, 'update']);
        Route::post('/{schedule}/execute', [Client\Servers\ScheduleController::class, 'execute']);
        Route::delete('/{schedule}', [Client\Servers\ScheduleController::class, 'delete']);

        Route::post('/{schedule}/tasks', [Client\Servers\ScheduleTaskController::class, 'store']);
        Route::post('/{schedule}/tasks/{task}', [Client\Servers\ScheduleTaskController::class, 'update']);
        Route::delete('/{schedule}/tasks/{task}', [Client\Servers\ScheduleTaskController::class, 'delete']);
    });

    Route::group(['prefix' => '/network'], function () {
        Route::get('/allocations', [Client\Servers\NetworkAllocationController::class, 'index']);
        Route::middleware([ResourceLimit::Allocation->middleware()])
            ->post('/allocations', [Client\Servers\NetworkAllocationController::class, 'store']);
        Route::post('/allocations/{allocation}', [Client\Servers\NetworkAllocationController::class, 'update']);
        Route::post('/allocations/{allocation}/primary', [Client\Servers\NetworkAllocationController::class, 'setPrimary']);
        Route::delete('/allocations/{allocation}', [Client\Servers\NetworkAllocationController::class, 'delete']);
    });

    Route::group(['prefix' => '/users'], function () {
        Route::get('/', [Client\Servers\SubuserController::class, 'index']);
        Route::middleware([ResourceLimit::Subuser->middleware()])
            ->post('/', [Client\Servers\SubuserController::class, 'store']);
        Route::get('/{user}', [Client\Servers\SubuserController::class, 'view']);
        Route::post('/{user}', [Client\Servers\SubuserController::class, 'update']);
        Route::delete('/{user}', [Client\Servers\SubuserController::class, 'delete']);
    });

    Route::group(['prefix' => '/backups'], function () {
        Route::get('/', [Client\Servers\BackupController::class, 'index']);
        Route::post('/', [Client\Servers\BackupController::class, 'store']);
        Route::get('/{backup}', [Client\Servers\BackupController::class, 'view']);
        Route::get('/{backup}/download', [Client\Servers\BackupController::class, 'download']);
        Route::post('/{backup}/lock', [Client\Servers\BackupController::class, 'toggleLock']);
        Route::middleware([ResourceLimit::Backup->middleware()])
            ->post('/{backup}/restore', [Client\Servers\BackupController::class, 'restore']);
        Route::delete('/{backup}', [Client\Servers\BackupController::class, 'delete']);
    });

    Route::group(['prefix' => '/startup'], function () {
        Route::get('/', [Client\Servers\StartupController::class, 'index']);
        Route::put('/variable', [Client\Servers\StartupController::class, 'update']);
    });

    Route::group(['prefix' => '/settings'], function () {
        Route::post('/rename', [Client\Servers\SettingsController::class, 'rename']);
        Route::post('/reinstall', [Client\Servers\SettingsController::class, 'reinstall']);
        Route::put('/docker-image', [Client\Servers\SettingsController::class, 'dockerImage']);
    });
});
PHPEOF

    # --- SettingsContainer.tsx (frontend) ---
    cat > resources/scripts/components/server/settings/SettingsContainer.tsx << 'TSEOF'
import React, { useState, useEffect } from 'react';
import TitledGreyBox from '@/components/elements/TitledGreyBox';
import { ServerContext } from '@/state/server';
import { useStoreState } from 'easy-peasy';
import RenameServerBox from '@/components/server/settings/RenameServerBox';
import FlashMessageRender from '@/components/FlashMessageRender';
import Can from '@/components/elements/Can';
import ReinstallServerBox from '@/components/server/settings/ReinstallServerBox';
import tw from 'twin.macro';
import Input from '@/components/elements/Input';
import Label from '@/components/elements/Label';
import ServerContentBlock from '@/components/elements/ServerContentBlock';
import isEqual from 'react-fast-compare';
import CopyOnClick from '@/components/elements/CopyOnClick';
import { ip } from '@/lib/formatters';
import { Button } from '@/components/elements/button/index';
import axios from 'axios';

export default () => {
    const username = useStoreState((state) => state.user.data!.username);
    const id = ServerContext.useStoreState((state) => state.server.data!.id);
    const uuid = ServerContext.useStoreState((state) => state.server.data!.uuid);
    const node = ServerContext.useStoreState((state) => state.server.data!.node);
    const sftp = ServerContext.useStoreState((state) => state.server.data!.sftpDetails, isEqual);

    const [hidden, setHidden] = useState<boolean | null>(null);
    const [loadingToggle, setLoadingToggle] = useState(false);

    useEffect(() => {
        axios
            .get(`/api/client/servers/${uuid}`)
            .then((response) => {
                const hiddenStatus =
                    response.data.attributes?.is_hidden || response.data.meta?.is_hidden;
                setHidden(!!hiddenStatus);
            })
            .catch(() => {
                setHidden(false);
            });
    }, [uuid]);

    const toggleHide = async () => {
        setLoadingToggle(true);
        try {
            const res = await axios.post(`/api/client/servers/${uuid}/toggle-hide`);
            setHidden(res.data.hidden);
        } catch (err) {
            console.error(err);
            alert('Gagal toggle hide!');
        }
        setLoadingToggle(false);
    };

    return (
        <ServerContentBlock title={'Settings'}>
            <FlashMessageRender byKey={'settings'} css={tw`mb-4`} />

            <TitledGreyBox title={'Privacy Settings'} css={tw`mb-6`}>
                <p css={tw`text-sm text-neutral-300 mb-3`}>
                    Hide this server from other admin users.
                </p>
                <Button onClick={toggleHide} disabled={loadingToggle || hidden === null}>
                    {hidden === null
                        ? 'Loading...'
                        : loadingToggle
                        ? 'Processing...'
                        : hidden
                        ? 'Unhide Server'
                        : 'Hide Server'}
                </Button>
            </TitledGreyBox>

            <div css={tw`md:flex`}>
                <div css={tw`w-full md:flex-1 md:mr-10`}>
                    <Can action={'file.sftp'}>
                        <TitledGreyBox title={'SFTP Details'} css={tw`mb-6 md:mb-10`}>
                            <div>
                                <Label>Server Address</Label>
                                <CopyOnClick text={`sftp://${ip(sftp.ip)}:${sftp.port}`}>
                                    <Input type={'text'} value={`sftp://${ip(sftp.ip)}:${sftp.port}`} readOnly />
                                </CopyOnClick>
                            </div>
                            <div css={tw`mt-6`}>
                                <Label>Username</Label>
                                <CopyOnClick text={`${username}.${id}`}>
                                    <Input type={'text'} value={`${username}.${id}`} readOnly />
                                </CopyOnClick>
                            </div>
                        </TitledGreyBox>
                    </Can>
                    <TitledGreyBox title={'Debug Information'} css={tw`mb-6 md:mb-10`}>
                        <div css={tw`flex items-center justify-between text-sm`}>
                            <p>Node</p>
                            <code css={tw`font-mono bg-neutral-900 rounded py-1 px-2`}>{node}</code>
                        </div>
                        <CopyOnClick text={uuid}>
                            <div css={tw`flex items-center justify-between mt-2 text-sm`}>
                                <p>Server ID</p>
                                <code css={tw`font-mono bg-neutral-900 rounded py-1 px-2`}>{uuid}</code>
                            </div>
                        </CopyOnClick>
                    </TitledGreyBox>
                </div>

                <div css={tw`w-full mt-6 md:flex-1 md:mt-0`}>
                    <Can action={'settings.rename'}>
                        <div css={tw`mb-6 md:mb-10`}>
                            <RenameServerBox />
                        </div>
                    </Can>
                    <Can action={'settings.reinstall'}>
                        <ReinstallServerBox />
                    </Can>
                </div>
            </div>
        </ServerContentBlock>
    );
};
TSEOF

    # 4. Build frontend
    echo "Membangun frontend..."
    yarn install --production=false 2>/dev/null || npm install
    yarn build 2>/dev/null || npm run build

    # 5. Clear cache
    php artisan route:clear
    php artisan config:cache
    php artisan view:clear
    php artisan cache:clear

    echo -e "${GREEN}====================================${NC}"
    echo -e "${GREEN} Fitur sembunyi server berhasil dipasang!${NC}"
    echo -e "${GREEN} Tombol ada di halaman Settings setiap server.${NC}"
    echo -e "${GREEN}====================================${NC}"
}

# ------------------------------------------------------------------------------
# Main loop
# ------------------------------------------------------------------------------
while true; do
    show_menu
    case $menu_choice in
        1) install_panel ;;
        2) apply_hide_feature ;;
        3) echo "Keluar." ; exit 0 ;;
        *) echo -e "${RED}Pilihan salah.${NC}" ;;
    esac
    read -p "Tekan Enter untuk lanjut..." dummy
done
