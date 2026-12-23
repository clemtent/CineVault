"""Validate and normalize uploaded account avatars before publishing them."""

import base64
import binascii
from contextlib import contextmanager
import io
import os
from pathlib import Path
import re
import secrets
import tempfile
import warnings


MAX_AVATAR_BYTES = 1536 * 1024
MAX_AVATAR_BASE64 = (MAX_AVATAR_BYTES + 2) // 3 * 4
_RASTER_FORMATS = {'JPEG', 'PNG', 'WEBP', 'GIF'}


class AvatarError(ValueError):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def normalize_avatar(data):
    if not data or len(data) > MAX_AVATAR_BYTES:
        raise AvatarError(400, 'Choisis une image de 1,5 Mio ou moins.')
    try:
        from PIL import Image, ImageOps, UnidentifiedImageError
    except ImportError:
        raise AvatarError(503, 'Le traitement des images est indisponible.') from None

    try:
        with warnings.catch_warnings():
            warnings.simplefilter('error', Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(data), formats=sorted(_RASTER_FORMATS)) as raw:
                if raw.width * raw.height > 16_000_000:
                    raise AvatarError(400, 'L’image dépasse 16 mégapixels.')
                # Lire une image raster réelle, appliquer l’orientation, puis
                # réencoder sans conserver le fichier ni les métadonnées d’origine.
                oriented = ImageOps.exif_transpose(raw)
                avatar = oriented.convert('RGBA')
                avatar.thumbnail((384, 384), Image.Resampling.LANCZOS)
                avatar.info.clear()
                output = io.BytesIO()
                avatar.save(output, format='PNG')
                return output.getvalue()
    except AvatarError:
        raise
    except (UnidentifiedImageError, OSError, ValueError, Image.DecompressionBombError,
            Image.DecompressionBombWarning, SyntaxError):
        raise AvatarError(400, 'Choisis une image PNG, JPEG, WebP ou GIF lisible.') from None


def _avatar_data(payload):
    encoded = payload.get('avatar_base64')
    if encoded is None or encoded == '':
        return None
    if not isinstance(encoded, str) or len(encoded) > MAX_AVATAR_BASE64:
        raise AvatarError(400, 'Choisis une image de 1,5 Mio ou moins.')
    try:
        decoded = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        raise AvatarError(400, 'Le contenu de l’image est invalide.') from None
    return normalize_avatar(decoded)


def _save_avatar(root, png):
    avatar_dir = Path(root) / 'static' / 'uploads' / 'avatars'
    name = f"avatar_regie_{secrets.token_hex(16)}.png"
    path = avatar_dir / name
    temporary = None
    try:
        avatar_dir.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=avatar_dir, suffix='.tmp', delete=False) as handle:
            temporary = Path(handle.name)
            handle.write(png)
        os.replace(temporary, path)
    except OSError:
        if temporary is not None:
            try:
                temporary.unlink(missing_ok=True)
            except OSError:
                pass
        raise AvatarError(503, 'Impossible d’enregistrer cette image sur le serveur.') from None
    return path


@contextmanager
def new_account_avatar(root, payload):
    color = payload.get('avatar_color') or '#64c8ff'
    if not isinstance(color, str) or not re.fullmatch(r'#[a-fA-F0-9]{6}', color):
        raise AvatarError(400, 'La couleur doit être au format #RRGGBB.')
    png = _avatar_data(payload)
    path = _save_avatar(root, png) if png is not None else None
    try:
        yield {'avatar_color': color.lower(), 'avatar_url': f'/static/uploads/avatars/{path.name}' if path else ''}
    except BaseException:
        if path is not None:
            try:
                path.unlink(missing_ok=True)
            except OSError:
                pass
        raise
