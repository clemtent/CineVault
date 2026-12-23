"""Administration du propriétaire Windows par le canal loopback privé."""
import os
from pathlib import Path
import re
import sqlite3
import sys
import threading
from contextlib import closing, contextmanager
from importlib.util import find_spec

import media_storage
from app.core.account_image import new_account_avatar
from app.core.console_source_storage import SourceStorage
from app.core import library_access
from app.core.library_preferences import LibraryPreferences, LibraryPreferenceError, is_custom_id
from app.core import library_sources as sources
from app.core import household_invitations
from app.core import signup_policy
from app.core.userdb import MemberDeletionRefused, OwnerSetupRequired, OwnerSetupUnavailable


_ACCOUNT_AVATAR_PATH = re.compile(r'/static/uploads/avatars/[A-Za-z0-9][A-Za-z0-9_-]{0,127}\.(?i:jpg|jpeg|png|webp|gif)')
_ACCOUNT_AVATAR_COLOR = re.compile(r'#[A-Fa-f0-9]{6}')


def account_avatar_fields(user):
    fields = {}
    avatar_url = user.get('avatar_url')
    avatar_color = user.get('avatar_color')
    if isinstance(avatar_url, str) and _ACCOUNT_AVATAR_PATH.fullmatch(avatar_url):
        fields['avatar_url'] = avatar_url
    if isinstance(avatar_color, str) and _ACCOUNT_AVATAR_COLOR.fullmatch(avatar_color):
        fields['avatar_color'] = avatar_color
    return fields


class AccountError(ValueError):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


class Management:
    def __init__(self, state, closed=None):
        self.state=state
        self.root=Path(state.get("BASE",Path(__file__).resolve().parents[2]))
        self.library_preferences = state.get('_library_preferences') or LibraryPreferences(self.root)
        self.defaults={}
        self.scan_lock=threading.Lock()
        self.source_lock = threading.RLock()
        self.source_storage = SourceStorage(self.root, closed if closed is not None else threading.Event())
        self._avatar_processor_available = find_spec('PIL') is not None

    def source_rows(self):
        return self.source_storage.enrich(self.roots())

    def roots(self):
        candidates={"movies":("app.core.scanner","NETWORK_SHARES"),"series":("app.core.series_scanner","SERIES_SHARES"),
                    "music":("music","MUSIC_ROOTS"),"clips":("music","VIDEO_ROOTS")}
        result=[]
        custom=sources.entries()
        for kind,(module,name) in candidates.items():
            obj=sys.modules.get(module)
            values=list(getattr(obj,name,[]) or []) if obj else []
            if kind not in self.defaults or not self.defaults[kind] and values:
                self.defaults[kind]=[p for p in values if not any(r["kind"]==kind and r["path"]==p for r in custom)]
            for path in sources.paths(kind,self.defaults[kind]):
                row=next((r for r in custom if r["kind"]==kind and r["path"]==path),None)
                result.append({"kind":kind,"path":path,"id":row["id"] if row else None,"custom":bool(row)})
        self.defaults.setdefault("youtube",[str(self.state.get("YT_DOWNLOADS") or r"D:\CineVault\downloads")])
        for kind in ('youtube', 'other'):
            for path in sources.paths(kind, self.defaults.get(kind, [])):
                row = next((r for r in custom if r['kind'] == kind and r['path'] == path), None)
                result.append({'kind': kind, 'path': path, 'id': row['id'] if row else None, 'custom': bool(row)})
        result.extend({**r, 'custom': True} for r in custom if is_custom_id(r['kind']))
        return result

    def libraries(self):
        return {'libraries': self.library_preferences.rows()}

    def change_library(self, action, data):
        with self.source_lock:
            result = self.library_preferences.change(action, data)
            clear = self.state.get('_libs_cache_clear')
            if callable(clear):
                clear()
            return result

    def add_source(self, data):
        kind, path = data.get('kind'), data.get('path')
        if not isinstance(path, str) or not os.path.isabs(path) or '\x00' in path:
            raise LibraryPreferenceError(400, 'Choisis un chemin de dossier absolu.')
        with self.source_lock:
            libraries = {r['id']: r for r in self.library_preferences.rows()}
            if not isinstance(kind, str) or kind not in libraries or not libraries[kind]['present']:
                raise LibraryPreferenceError(400, 'Choisis une bibliothèque existante.')
            candidate = Path(path).resolve()
            for row in self.roots():
                original = Path(row['path']).resolve()
                if row['kind'] == kind and candidate == original:
                    return {'ok': True}
                if is_custom_id(kind) or is_custom_id(row['kind']):
                    if original.is_relative_to(candidate) or candidate.is_relative_to(original):
                        other = libraries.get(row['kind'], {}).get('label', row['kind'])
                        raise LibraryPreferenceError(409, f'Ce dossier chevauche une source de « {other} ». '
                                                     'Choisis un dossier distinct ou retire l’autre source dans Régie.')
            sources.add(kind, path)
            self.apply()
        return {'ok': True}

    def remove_source(self, source_id):
        with self.source_lock:
            self.roots()
            sources.remove(source_id)
            self.apply()

    def apply(self):
        self.roots()
        for kind,module,name in (("movies","app.core.scanner","NETWORK_SHARES"),("series","app.core.series_scanner","SERIES_SHARES"),
                                 ("music","music","MUSIC_ROOTS"),("clips","music","VIDEO_ROOTS")):
            obj=sys.modules.get(module)
            if obj: setattr(obj,name,sources.paths(kind,self.defaults.get(kind,[])))
        # Les prochaines requêtes reconstruiront leurs racines et listes en cache.
        for key in ('_media_roots_state', '_lib_roots_state', '_other_cache'):
            cache = self.state.get(key)
            if isinstance(cache, dict):
                cache['ts'] = 0
        path_cache = self.state.get('_lib_path_cache')
        if isinstance(path_cache, dict):
            path_cache.clear()

    def browse(self,path,offset=0,query=''):
        listing=media_storage.directory(path,offset,query)
        # L'index existant distingue les fichiers reconnus des médias non indexés.
        indexed=set()
        for name,tables in (("movies.db",("movies","episodes")),("music.db",("tracks","videos"))):
            try:
                with closing(sqlite3.connect((self.root/"cache"/name).as_uri()+"?mode=ro",uri=True,timeout=.05)) as conn:
                    for table in tables:
                        try:
                            column="path" if table in {"tracks","videos"} else "file_path"
                            for row in conn.execute(f"SELECT {column} FROM {table} WHERE {column} LIKE ?",(path.rstrip('\\/')+'%',)):
                                indexed.add(os.path.normcase(str(row[0])))
                        except sqlite3.Error: pass
            except sqlite3.Error: pass
        for item in listing.get("entries",[]):
            item["indexed"]=os.path.normcase(item["path"]) in indexed
        return listing

    @property
    def accounts_supported(self):
        return callable(self.state.get('get_user_db')) and callable(self.state.get('_is_admin'))

    @property
    def avatar_upload_supported(self):
        return self.accounts_supported and self._avatar_processor_available

    @contextmanager
    def _account_service(self):
        if not self.accounts_supported:
            raise AccountError(503, 'Le service des comptes est indisponible.')
        db = self.state['get_user_db']()
        try:
            yield db, self.state['_is_admin']
        finally:
            db.close_thread_connection()

    def _account_row(self, user, overrides, is_admin):
        admin = is_admin(user)
        libraries = self.library_preferences.account_labels()
        allowed = library_access.effective(overrides, admin, libraries)
        row = {
            'id': user['id'],
            'username': user['username'],
            'display_name': user['display_name'],
            'role': 'admin' if admin else 'member',
            'library_access': {row['id']: row['id'] in allowed for row in libraries},
            **account_avatar_fields(user),
        }
        created_at = user.get('created_at')
        if type(created_at) is int and 0 < created_at <= 253402300799:
            row['created_at'] = created_at
        return row

    def _account_grants(self, data):
        grants = data.get('library_access') if isinstance(data, dict) else None
        ids = {row['id'] for row in self.library_preferences.account_labels()}
        if not isinstance(grants, dict) or any(
                key not in ids or not isinstance(value, bool)
                for key, value in grants.items()):
            raise AccountError(400, 'Les accès aux bibliothèques sont invalides.')
        return grants

    def accounts(self):
        with self._account_service() as (db, is_admin):
            setup_required = db.owner_setup_required()
            users = db.list_users()
            overrides = db.all_library_overrides()
            return {
                'accounts': [self._account_row(user, overrides.get(user['id'], {}), is_admin) for user in users],
                'libraries': self.library_preferences.account_labels(),
                'owner_setup_required': setup_required and not users,
                'member_deletion_supported': True,
            }

    @staticmethod
    def _account_credentials(data):
        if not isinstance(data, dict):
            raise AccountError(400, 'Les renseignements du compte sont invalides.')
        username = data.get('username')
        name = data.get('display_name')
        password = data.get('password')
        if not isinstance(username, str) or not re.fullmatch(r'[A-Za-z0-9_.-]{3,40}', username.strip()):
            raise AccountError(400, 'Utilise de 3 à 40 lettres, chiffres, points, tirets ou traits de soulignement.')
        if not isinstance(name, str) or not 1 <= len(name.strip()) <= 80:
            raise AccountError(400, 'Saisis un nom affiché de 1 à 80 caractères.')
        if not isinstance(password, str) or not 8 <= len(password) <= 128:
            raise AccountError(400, 'Le mot de passe doit contenir de 8 à 128 caractères.')
        return username.strip(), name.strip(), password

    def create_account(self, data):
        grants = self._account_grants(data)
        username, name, password = self._account_credentials(data)
        with self._account_service() as (db, is_admin):
            with new_account_avatar(self.root, data) as avatar:
                try:
                    user = db.create_user(username, name, password, library_access=grants,
                                          require_initialized=True, **avatar)
                except OwnerSetupRequired as exc:
                    raise AccountError(409, str(exc)) from None
                except ValueError:
                    raise AccountError(409, 'Cet identifiant est déjà utilisé.') from None
            return {'ok': True, 'account': self._account_row(user, grants, is_admin)}

    def create_owner(self, data):
        username, name, password = self._account_credentials(data)
        with self._account_service() as (db, is_admin):
            with new_account_avatar(self.root, data) as avatar:
                try:
                    user = db.create_first_owner(username, name, password, **avatar)
                except OwnerSetupUnavailable as exc:
                    raise AccountError(409, str(exc)) from None
            return {'ok': True, 'account': self._account_row(user, {}, is_admin)}

    def invitations(self):
        with self._account_service() as (db, _):
            return household_invitations.list_invitations(db, libraries=self.library_preferences.account_labels())

    def create_invitation(self, data):
        with self._account_service() as (db, _):
            return household_invitations.create_invitation(db, data, libraries=self.library_preferences.account_labels())

    def revoke_invitation(self, data):
        with self._account_service() as (db, _):
            return household_invitations.revoke_invitation(db, data)

    def signup_settings(self):
        with self._account_service() as (db, _):
            return {'ok': True, 'policy': signup_policy.get_policy(db)}

    def update_signup_settings(self, data):
        policy = data.get('policy') if isinstance(data, dict) else None
        if policy not in signup_policy.POLICIES:
            raise AccountError(400, 'Ce choix n’est pas reconnu.')
        with self._account_service() as (db, _):
            signup_policy.set_policy(db, policy)
        return {'ok': True, 'policy': policy}

    def update_account_access(self, data):
        grants = self._account_grants(data)
        user_id = data.get('id')
        if type(user_id) is not int or user_id < 1:
            raise AccountError(400, 'Compte invalide.')
        with self._account_service() as (db, is_admin):
            user = db.get_user_by_id(user_id)
            if user is None:
                raise AccountError(404, 'Ce compte est introuvable.')
            if is_admin(user):
                raise AccountError(409, 'Un administrateur conserve l’accès à toutes les bibliothèques.')
            if not db.set_library_accesses(user_id, grants):
                raise AccountError(404, 'Ce compte est introuvable.')
            clear = self.state.get('_libs_cache_clear')
            if callable(clear):
                clear()
            account = self._account_row(user, db.library_overrides(user_id), is_admin)
            return {'ok': True, 'account': account}

    def delete_member(self, data):
        if not isinstance(data, dict):
            raise AccountError(400, 'La confirmation du compte est invalide.')
        user_id, username = data.get('id'), data.get('username')
        if type(user_id) is not int or not 0 < user_id < 2**63 or not isinstance(username, str) or not username:
            raise AccountError(400, 'La confirmation du compte est invalide.')
        with self._account_service() as (db, _):
            try:
                if not db.delete_member(user_id, username):
                    raise AccountError(404, 'Ce compte est introuvable.')
            except MemberDeletionRefused as exc:
                raise AccountError(409, str(exc)) from None
            clear = self.state.get('_libs_cache_clear')
            if callable(clear):
                clear()
        return {'ok': True, 'id': user_id}

    def requests(self):
        get=self.state.get("get_user_db")
        if not get: raise ValueError("Le service des demandes n’est pas disponible")
        enrich = self.state.get('_requests_fill_metadata_bg')
        if callable(enrich):
            enrich()
        rows=get().list_requests(None)
        public=self.state.get("_request_public")
        idx=self.state.get("_requests_library_index")
        index=idx() if idx else None
        return {"requests":[public(r,index) if public else r for r in rows]}

    def request_update(self,data):
        allowed={"pending","accepted","added","refused","not_found"}
        status=data.get("status")
        if status is not None and status not in allowed: raise ValueError("Statut inconnu")
        if status is None and 'note' not in data: raise ValueError('Aucune modification demandée')
        get=self.state.get("get_user_db")
        if not get: raise ValueError("Le service des demandes n’est pas disponible")
        note=str(data.get("note") or "")[:2000] if 'note' in data else None
        db=get(); req_id=int(data['id']); auto=None
        if status is not None:
            current=db.get_request(req_id) if hasattr(db,'get_request') else None
            present=self.state.get('_request_in_library')
            index=self.state.get('_requests_library_index')
            in_library=bool(current and present and index and present(current,index()))
            auto=0 if status in getattr(db,'REQ_OPEN',{'pending','accepted'}) and in_library else 1
        result=db.update_request(req_id,status=status,admin_note=note,auto_status=auto)
        if not result: raise ValueError("Demande introuvable")
        return {"ok":True,"request":result}

    def scan(self,kind):
        if is_custom_id(kind):
            library = next((r for r in self.library_preferences.rows() if r['id'] == kind and r['present']), None)
            catalog = self.state.get('_custom_catalog')
            if not library or catalog is None:
                raise ValueError('Bibliothèque indisponible')
            target, args = catalog.snapshot, (library, True)
        elif kind not in sources.KINDS and kind!="all": raise ValueError("Catégorie inconnue")
        elif kind == 'youtube':
            from library_updates import bump
            bump('youtube')
            return {'ok':True,'message':'Catalogue YouTube actualisé'}
        elif kind == 'other':
            target = self.state.get('_refresh_other_catalog')
            if not callable(target):
                raise ValueError('Catalogue privé indisponible')
            args = ()
        elif kind in {"music","clips"}:
            module=sys.modules.get("music")
            target=getattr(module,"_scan_library",None)
            if not target: raise ValueError("Service musical indisponible")
            args=()
        else:
            target=self.state.get("library_scan")
            if not target: raise ValueError("Service d’indexation indisponible")
            args=(kind if kind in {"movies","series"} else "all",False)
        if not self.scan_lock.acquire(blocking=False): raise ValueError('Une indexation est déjà demandée depuis la console')
        def run():
            try:
                target(*args)
                if kind=='all':
                    music=sys.modules.get('music')
                    if music and hasattr(music,'_scan_library'): music._scan_library()
            finally:self.scan_lock.release()
        threading.Thread(target=run,name="cv-console-indexation",daemon=True).start()
        return {"ok":True,"message":"Indexation demandée en arrière-plan"}
