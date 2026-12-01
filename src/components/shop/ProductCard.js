'use client';

import StarRating from './StarRating';
import LikeButton from './LikeButton';
import Img from '@/components/ui/Img';
import CategoryIcon from './CategoryIcon';
import { formatSold, saleInfo } from '@/lib/shopFeatures';
import { formatPeso } from '@/lib/orders';

const CATEGORY_ICONS = {
  handicrafts: '🧺',
  food: '🍽️',
  souvenirs: '🎁',
  weavings: '🧵',
  art: '🎨',
};

/** "clothing-apparel" -> "Clothing Apparel", for a category the list does not know. */
const prettyCategory = (slug) =>
  String(slug || '')
    .replace(/-/g, ' ')
    .replace(/\b\w/g, (c) => c.toUpperCase());

/**
 * One product in the storefront grid. The card shows what a shopper compares
 * at a glance - photo, name, shop, rating, price, stock - and keeps the long
 * description and the artisan for the product window, which opens from the
 * photo or the name.
 */
export default function ProductCard({
  product,
  onAddToCart,
  onBuyNow,
  onViewDetails,
  sellerInfo,
  reviewSummary,
  onViewShop,
  sold = 0,
  liked = false,
  onToggleLike,
  categoryInfo,
}) {
  // One reading of the stock for the badge, the label and the buttons, so they
  // can never disagree about whether something is sold out. Number() also
  // treats a stock of null, or "0" returned as text, as sold out.
  const stock = Number(product.stock) || 0;
  const soldOut = stock <= 0;
  const sale = saleInfo(product);
  const hasRating = Boolean(reviewSummary && reviewSummary.count > 0);
  const openDetails = () => onViewDetails && onViewDetails(product);

  return (
    <article className="group flex h-full flex-col overflow-hidden rounded-2xl border border-gray-200 bg-white transition-shadow duration-200 hover:border-gray-300 hover:shadow-lg">
      {/* Photo */}
      <div
        className="relative aspect-square w-full flex-shrink-0 cursor-pointer overflow-hidden bg-gray-100"
        onClick={openDetails}
        role="button"
        tabIndex={0}
        aria-label={`View details for ${product.name}`}
        onKeyDown={(event) => {
          // Only the photo box itself: Enter on the heart inside it must not
          // also open the product.
          if (event.target !== event.currentTarget) return;
          if (event.key === 'Enter' || event.key === ' ') {
            event.preventDefault();
            openDetails();
          }
        }}
      >
        {product.image_url ? (
          <Img
            src={product.image_url}
            alt={product.name}
            sizes="(min-width: 1280px) 22vw, (min-width: 768px) 30vw, 50vw"
            className={`absolute inset-0 h-full w-full object-cover transition-transform duration-500 group-hover:scale-105 ${
              soldOut ? 'opacity-50 grayscale' : ''
            }`}
          />
        ) : (
          <div className="flex h-full w-full flex-col items-center justify-center text-gray-400">
            <svg className="mb-2 h-12 w-12" fill="none" stroke="currentColor" viewBox="0 0 24 24" aria-hidden="true">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M4 16l4.586-4.586a2 2 0 012.828 0L16 16m-2-2l1.586-1.586a2 2 0 012.828 0L20 14m-6-6h.01M6 20h12a2 2 0 002-2V6a2 2 0 00-2-2H6a2 2 0 00-2 2v12a2 2 0 002 2z" />
            </svg>
            <span className="text-xs font-medium">No photo yet</span>
          </div>
        )}

        {/* Status badges, top left, one under the other */}
        <div className="pointer-events-none absolute left-2.5 top-2.5 flex flex-col items-start gap-1.5">
          {soldOut ? (
            <span className="rounded-md bg-gray-900/85 px-2 py-1 text-[11px] font-bold uppercase tracking-wide text-white">
              Sold out
            </span>
          ) : (
            <>
              {sale && (
                <span className="rounded-md bg-red-600 px-2 py-1 text-[11px] font-bold text-white shadow-sm">
                  -{sale.percent}%
                </span>
              )}
              {stock <= 5 && (
                <span className="rounded-md bg-amber-400 px-2 py-1 text-[11px] font-bold text-amber-950 shadow-sm">
                  Only {stock} left
                </span>
              )}
            </>
          )}
        </div>

        {onToggleLike && (
          <div className="absolute right-2.5 top-2.5">
            <LikeButton liked={liked} onToggle={() => onToggleLike(product)} productName={product.name} size="sm" />
          </div>
        )}
      </div>

      {/* Details */}
      <div className="flex flex-1 flex-col p-3 sm:p-4">
        {product.category && (
          <p className="mb-1 flex items-center gap-1 text-[11px] font-semibold uppercase tracking-wide text-gray-500">
            <span className="inline-flex" aria-hidden="true">
              <CategoryIcon icon={categoryInfo?.icon || CATEGORY_ICONS[product.category]} fallback="🏷️" className="h-3.5 w-3.5" />
            </span>
            <span className="truncate">{categoryInfo?.label || prettyCategory(product.category)}</span>
          </p>
        )}

        <button
          type="button"
          onClick={openDetails}
          className="line-clamp-2 min-h-[2.5rem] text-left text-sm font-semibold leading-5 text-gray-900 transition-colors hover:text-blue-700 sm:text-[15px]"
        >
          {product.name}
        </button>

        {sellerInfo && (
          <p className="mt-1 truncate text-xs text-gray-500">
            by{' '}
            {onViewShop ? (
              <button
                type="button"
                onClick={(event) => {
                  event.stopPropagation();
                  onViewShop();
                }}
                title={`Visit ${sellerInfo.business_name}`}
                className="font-medium text-blue-700 underline-offset-2 hover:underline"
              >
                {sellerInfo.business_name}
              </button>
            ) : (
              <span className="font-medium text-gray-700">{sellerInfo.business_name}</span>
            )}
          </p>
        )}

        {(hasRating || sold > 0) && (
          <div className="mt-2 flex flex-wrap items-center gap-x-1.5 gap-y-1 text-xs text-gray-500">
            {hasRating && (
              <>
                <StarRating rating={reviewSummary.average} />
                <span className="font-semibold text-gray-800">{reviewSummary.average.toFixed(1)}</span>
                <span>({reviewSummary.count})</span>
              </>
            )}
            {hasRating && sold > 0 && <span className="text-gray-300" aria-hidden="true">·</span>}
            {sold > 0 && <span>{formatSold(sold)} sold</span>}
          </div>
        )}

        {/* Price and buttons sit at the bottom of every card, so cards in a
            row line up whatever the length of the name above. */}
        <div className="mt-auto pt-3">
          <div className="flex flex-wrap items-baseline justify-between gap-x-2 gap-y-0.5">
            <div className="flex min-w-0 flex-wrap items-baseline gap-x-1.5">
              <span className="text-lg font-bold tabular-nums text-gray-900 sm:text-xl">
                ₱{formatPeso(Number(product.price || 0))}
              </span>
              {sale && (
                <span className="text-xs tabular-nums text-gray-400 line-through">₱{formatPeso(sale.original)}</span>
              )}
            </div>
            <span
              className={`text-xs font-medium ${
                soldOut ? 'text-red-600' : stock <= 5 ? 'text-amber-700' : 'text-gray-500'
              }`}
            >
              {soldOut ? 'Out of stock' : `${stock} in stock`}
            </span>
          </div>

          {soldOut ? (
            <button
              type="button"
              disabled
              className="mt-3 flex min-h-[40px] w-full cursor-not-allowed items-center justify-center rounded-lg bg-gray-100 text-sm font-semibold text-gray-400"
            >
              Out of stock
            </button>
          ) : (
            <div className="mt-3 flex gap-2">
              <button
                type="button"
                onClick={() => onAddToCart(product)}
                aria-label={`Add ${product.name} to cart`}
                title="Add to cart"
                className="flex min-h-[40px] w-11 flex-shrink-0 items-center justify-center rounded-lg border border-blue-600 text-blue-600 transition-colors hover:bg-blue-50 sm:w-auto sm:flex-1 sm:gap-1.5 sm:px-3"
              >
                <svg className="h-4 w-4 flex-shrink-0" fill="none" stroke="currentColor" viewBox="0 0 24 24" aria-hidden="true">
                  <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={2} d="M3 3h2l.4 2M7 13h10l4-8H5.4M7 13L5.4 5M7 13l-2.293 2.293c-.63.63-.184 1.707.707 1.707H17m0 0a2 2 0 100 4 2 2 0 000-4zm-8 2a2 2 0 11-4 0 2 2 0 014 0z" />
                </svg>
                <span className="hidden whitespace-nowrap text-sm font-semibold sm:inline">Add to Cart</span>
              </button>
              <button
                type="button"
                onClick={() => (onBuyNow ? onBuyNow(product) : onAddToCart(product))}
                className="flex min-h-[40px] flex-1 items-center justify-center whitespace-nowrap rounded-lg bg-blue-600 px-3 text-sm font-semibold text-white shadow-sm transition-colors hover:bg-blue-700"
              >
                Buy Now
              </button>
            </div>
          )}
        </div>
      </div>
    </article>
  );
}
