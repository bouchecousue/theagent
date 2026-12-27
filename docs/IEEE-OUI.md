# Base constructeur MAC hors ligne

`Resources/IEEEOUI.tsv` contient un instantané des registres publics MA-L,
MA-M et MA-S de l’IEEE Registration Authority. L’application l’utilise
localement : aucune adresse MAC n’est envoyée à un service de recherche.

Une adresse multicast, non spécifiée ou administrée localement n’est jamais
présentée comme la preuve d’un constructeur. Une absence de correspondance
reste affichée comme inconnue.

La date de l’instantané et les empreintes des sources figurent dans l’en-tête
du fichier TSV. La base doit être rafraîchie et ses conditions de redistribution
revérifiées avant une diffusion publique de l’application.
