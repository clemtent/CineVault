InterUI-Bold.ttf est une version SFNT de la police Inter déjà présente dans
assets/media/fonts/InterVariable.woff2 (axe wght fixé à 700, autres axes conservés).
Elle sert uniquement aux mesures des libellés dans Flutter Test : Ahem utilise
des caractères carrés qui ne représentent pas les polices de l'application.
Ce dossier n'est pas embarqué dans l'APK. Les métadonnées de licence de la police
source sont conservées dans le fichier.

Régénération avec fontTools : ouvrir le WOFF2 avec TTFont, appliquer
instantiateVariableFont(font, {'wght': 700}), fixer font.flavor = None puis sauver.
