"""Lossless local image normalization and bounded compositing."""
import base64
import io
import warnings
from PIL import Image, ImageChops, ImageFilter, ImageOps

Image.MAX_IMAGE_PIXELS = 24_000_000
MAX_BYTES = 20 * 1024 * 1024


def decode_image(value, mask=False):
    if not isinstance(value, str):
        raise ValueError('Choose a PNG, JPEG, or WebP image.')
    value = value.split(',', 1)[-1]
    if len(value) > MAX_BYTES * 4 // 3 + 16:
        raise ValueError('Each image must be smaller than 20 MB.')
    try:
        raw = base64.b64decode(value, validate=True)
        with warnings.catch_warnings():
            warnings.simplefilter('error', Image.DecompressionBombWarning)
            im = Image.open(io.BytesIO(raw))
            if im.format not in ('PNG', 'JPEG', 'WEBP'):
                raise ValueError('Use PNG, JPEG, or WebP.')
            im.load()
            im = ImageOps.exif_transpose(im)
            if max(im.size) > 10000 or min(im.size) < 16:
                raise ValueError('Image dimensions must be between 16 and 10,000 pixels.')
            if not mask and 'A' in im.getbands():
                bg = Image.new('RGBA', im.size, 'white')
                bg.alpha_composite(im.convert('RGBA'))
                im = bg
            return im.convert('L' if mask else 'RGB')
    except (ValueError, OSError, Image.DecompressionBombError, Image.DecompressionBombWarning) as exc:
        raise ValueError('Invalid image: ' + str(exc)) from exc


def png_bytes(im):
    out = io.BytesIO()
    im.save(out, 'PNG')
    return out.getvalue()


def base64_png(im):
    return base64.b64encode(png_bytes(im)).decode()


def face_rect(box, size):
    if not isinstance(box, list) or len(box) != 4:
        raise ValueError('Mark the face on the original image first.')
    x, y, w, h = [float(v) for v in box]
    if not all(0 <= v <= 1 for v in (x, y, w, h)) or w < .01 or h < .01 or x+w > 1.001 or y+h > 1.001:
        raise ValueError('The face region must be inside the image.')
    iw, ih = size
    return (int(x*iw), int(y*ih), min(iw, int((x+w)*iw+.5)), min(ih, int((y+h)*ih+.5)))


def protection_mask(mask, original_size, box, feather=2):
    # A blurred edge never expands permission to edit: min with the original mask.
    mask = mask.convert('L').resize(original_size, Image.Resampling.NEAREST)
    if feather:
        mask = ImageChops.darker(mask, mask.filter(ImageFilter.GaussianBlur(feather)))
    # Protect a small margin around the marked face, after feathering.
    rect = face_rect(box, original_size)
    x0, y0, x1, y1 = rect
    pad = max(2, int((x1-x0)*.08))
    mask.paste(0, (max(0,x0-pad), max(0,y0-pad), min(original_size[0],x1+pad), min(original_size[1],y1+pad)))
    return mask


def composite(original, generated, mask):
    generated = generated.convert('RGB').resize(original.size, Image.Resampling.LANCZOS)
    final = Image.composite(generated, original, mask)
    protected = mask.point(lambda p: 255 if p == 0 else 0)
    diff = ImageChops.difference(original, final)
    # Check every protected pixel, across all three channels.
    changed = any(ImageChops.multiply(ch, protected).getbbox() for ch in diff.split())
    return final, {'protected_pixels_unchanged': not changed,
                   'protected_pixel_count': protected.histogram()[255],
                   'scope': 'Normalized original RGB pixels outside the editable mask, including the face region.'}
