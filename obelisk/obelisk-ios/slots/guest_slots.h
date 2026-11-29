/* guest_slots.h : espace invité clairsemé traduit par une table de tranches (ADR-0009, option C).
 *
 * L'invité voit ses 2^47 octets. L'hôte n'a des adresses que pour les tranches (64 Mio par
 * défaut, paramétrable, voir gs_pool_create_ex) où
 * l'invité a projeté quelque chose. Elles sont prises dans une réserve partagée par tous les
 * espaces du processus (mode mono, ADR-0005).
 *
 * Table : une entrée de 8 octets par tranche invitée (2^21 entrées, 16 Mio d'adresses, avec
 * les tranches par défaut). Une entrée vaut 0 si la tranche n'a pas d'hôte. Sinon elle vaut le
 * décalage hôte(tranche) - invité(tranche), donc hôte(g) = g + table[g >> shift]. Le JIT fait :
 *     lsr chk,g,#47 ; cbnz chk,faute ; lsr chk,g,#shift ; ldr chk,[TABLE,chk,lsl #3]
 *     cbz chk,faute ; add dst,g,chk
 * Deux tranches invitées consécutives posées sur deux tranches hôtes consécutives ont le même
 * décalage : un accès qui franchit leur frontière est correct.
 *
 * Invariant d'isolation (vérifié par gs_check) : si la tranche hôte h est active pour la
 * tranche invitée s de l'espace S, alors la tranche hôte h+1 est soit inactive (sans accès),
 * soit active pour la tranche s+1 du même espace S. Un accès de quelques octets qui déborde de
 * la fin d'une tranche ne peut donc jamais atteindre la mémoire d'une autre tranche ou d'un
 * autre espace : il faute, et gs_h2g retrouve l'adresse invitée exacte. La réserve garde une
 * tranche finale jamais attribuée pour le même effet.
 *
 * Concurrence : un mutex de réserve sérialise gs_map, gs_unmap et gs_h2g. Les entrées de la
 * table sont écrites par stockage atomique, et le JIT les lit sans verrou. Une tranche hôte
 * libérée reste « retirée » dans son espace jusqu'à sa destruction : un thread qui a déjà
 * traduit une adresse ne peut pas toucher la mémoire d'un autre espace.
 */
#ifndef GUEST_SLOTS_H
#define GUEST_SLOTS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Tailles paramétrables par réserve (gs_pool_create_ex). La taille de tranche est 2^shift :
 * table = 2^(47 - shift) entrées de 8 octets par espace (adresses seulement, les pages non lues
 * ne coûtent pas de RAM), soit 16 Mio à 26, 64 Mio à 24, 256 Mio à 22, 1 Mio à 30. */
#define GS_GUEST_BITS 47u
#define GS_SHIFT_DEFAULT 26u
#define GS_SHIFT_MIN 21u
#define GS_SHIFT_MAX 30u
/* Table inverse de chaque espace, posée juste sous sa table : une entrée par tranche hôte de
 * la réserve, qui vaut le décalage si la tranche est active POUR CET ESPACE, 0 sinon. Le JIT
 * l'utilise quand un pointeur hôte avance pas à pas (boucles REP, éléments vectoriels) :
 * rev = table - rev_bytes, index = ((h - base de la réserve) >> shift) sur rev_bits bits.
 * rev_bits est le plus petit dans [MIN, MAX] tel que 2^rev_bits >= tranches + 2 : l'index de
 * la garde finale et celui d'un pointeur passé sous la base (qui reboucle sur les derniers
 * index) tombent sur des entrées à 0. MIN : rev_bytes multiple de 4 Kio (immédiat du JIT). */
#define GS_REV_BITS_MIN 9u
#define GS_REV_BITS_MAX 20u
#define GS_POOL_MAX_SLOTS ((1ull << GS_REV_BITS_MAX) - 2)
/* Réserve proposée sur iOS (ADR-0009, « Paramètres après J2.3 ») : la moitié des 64 Gio d'un
 * seul tenant mesurés avec increased-memory-limit sur iPhone 15 Pro Max, iOS 27.2. */
#define GS_POOL_BYTES_IOS (32ull << 30)

typedef struct gs_pool gs_pool;
typedef struct gs_space gs_space;

/* Réserve `bytes` d'adresses hôtes (arrondi à la tranche, plus une tranche de garde finale),
 * sans accès, en tranches de 2^shift octets. Renvoie 0 ou -errno (-EINVAL si shift est hors
 * de [GS_SHIFT_MIN, GS_SHIFT_MAX] ou s'il y a moins de 2 tranches). Au-delà de
 * GS_POOL_MAX_SLOTS tranches, la réserve est tronquée. */
int gs_pool_create_ex(uint64_t bytes, unsigned shift, gs_pool **out);
/* Tranches de 2^GS_SHIFT_DEFAULT octets. */
int gs_pool_create(uint64_t bytes, gs_pool **out);
/* Échoue (-EBUSY) s'il reste des espaces. */
int gs_pool_destroy(gs_pool *p);
uint64_t gs_pool_base(const gs_pool *p);
uint64_t gs_pool_slots(const gs_pool *p);  /* tranches attribuables */
uint64_t gs_pool_active(const gs_pool *p); /* tranches actives, tous espaces */
unsigned gs_pool_shift(const gs_pool *p);    /* taille de tranche = 1 << shift */
unsigned gs_pool_rev_bits(const gs_pool *p); /* largeur d'index de la table inverse */
/* Adresses hôtes prises par un espace : table inverse + table. */
uint64_t gs_space_bytes(const gs_pool *p);

int gs_space_create(gs_pool *p, gs_space **out);
/* Rend toutes les tranches (actives et retirées) à la réserve et libère la table. */
void gs_space_destroy(gs_space *s);
/* Adresse de la table, à charger dans le registre TABLE du JIT. */
const int64_t *gs_space_table(const gs_space *s);
/* Table inverse de l'espace (= gs_space_table(s) - 8 << rev_bits). */
const int64_t *gs_space_rev(const gs_space *s);

/* Donne un hôte à toutes les tranches couvrant [g, g+len). Tout ou rien : -ENOMEM si la
 * réserve ne peut pas respecter l'invariant, -EINVAL hors de [0, 2^47). Les nouvelles
 * tranches hôtes sont vides (sans accès) : l'appelant les protège page par page. */
int gs_map(gs_space *s, uint64_t g, uint64_t len);
/* Retire l'hôte des tranches entièrement contenues dans [g, g+len). L'appelant (LKD) ne
 * l'appelle que pour des tranches où l'invité n'a plus rien de projeté. */
int gs_unmap(gs_space *s, uint64_t g, uint64_t len);

/* Traduction. NULL si la tranche n'a pas d'hôte ou si g >= 2^47. */
void *gs_g2h(const gs_space *s, uint64_t g);

/* Nombre d'octets à partir de g (au plus len) dont l'hôte est contigu : même décalage sur
 * toutes les tranches traversées. 0 si g n'a pas d'hôte. Les copies de LKD bouclent dessus. */
uint64_t gs_contig(const gs_space *s, uint64_t g, uint64_t len);

/* Traduction inverse d'une adresse hôte en faute. Couvre aussi la tranche de garde qui suit
 * une tranche active : l'adresse invitée est alors dans la tranche invitée suivante. Renvoie 0
 * et remplit *space et *g, ou -ENOENT si h n'appartient à aucun espace. */
/* Première adresse >= g dont la tranche a un hôte dans s (g lui-même si sa tranche en a un), ou 2^47.
 * Coût proportionnel au nombre de tranches de la réserve, pas à l'espace invité. */
uint64_t gs_next_hosted(const gs_space *s, uint64_t g);
int gs_h2g(gs_pool *p, uint64_t h, gs_space **space, uint64_t *g);

/* Vérifie l'invariant d'isolation et la cohérence table/propriétaires. 0 si correct. */
int gs_check(gs_pool *p);

#ifdef __cplusplus
}
#endif

#endif
